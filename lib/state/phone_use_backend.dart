part of 'phone_use_service.dart';

/// Safety & execution state of Polyglot PDA's on-device Phone Use engine
/// (ADR 0011 Stage 2).
enum PhoneUseRunState { idle, active, emergencyStopped }

/// Immutable audit log entry recorded for every Phone Use inspection or action.
@immutable
final class PhoneUseAuditEntry {
  const PhoneUseAuditEntry({
    required this.timestamp,
    required this.tool,
    required this.summary,
    required this.allowed,
    this.foregroundPackage = '',
  });

  final DateTime timestamp;
  final String tool;
  final String summary;
  final bool allowed;
  final String foregroundPackage;
}

/// Snapshot of the Android Phone Use backend readiness and active foreground
/// window context.
@immutable
final class PhoneUseStatus {
  const PhoneUseStatus({
    this.accessibilityEnabled = false,
    this.serviceConnected = false,
    this.isAccessibilityTool,
    this.imeAvailable = false,
    this.hasInputConnection = false,
    this.serviceFlags = 0,
    this.serviceCapabilities = 0,
    this.windowCount = 0,
    this.windowsSummary = '',
    this.sdkInt = 0,
    this.supportsScreenshot = false,
    this.screenWidthPx = 0,
    this.screenHeightPx = 0,
    this.density = 1.0,
    this.screenOn = true,
    this.deviceLocked = false,
    this.foregroundPackage = '',
    this.foregroundClass = '',
    this.emergencyStopped = false,
    this.emergencyStopReason,
  });

  factory PhoneUseStatus.fromMap(Map<Object?, Object?> raw) {
    int readInt(String key) {
      final v = raw[key];
      if (v is int) return v;
      if (v is num) return v.toInt();
      return 0;
    }

    double readDouble(String key, double fallback) {
      final v = raw[key];
      if (v is num) return v.toDouble();
      return fallback;
    }

    final rawA11yTool = raw['isAccessibilityTool'];
    return PhoneUseStatus(
      accessibilityEnabled: raw['accessibilityEnabled'] == true,
      serviceConnected: raw['serviceConnected'] == true,
      isAccessibilityTool: rawA11yTool is bool ? rawA11yTool : null,
      imeAvailable: raw['imeAvailable'] == true,
      hasInputConnection: raw['hasInputConnection'] == true,
      serviceFlags: readInt('serviceFlags'),
      serviceCapabilities: readInt('serviceCapabilities'),
      windowCount: readInt('windowCount'),
      windowsSummary: (raw['windowsSummary'] as String?)?.trim() ?? '',
      sdkInt: readInt('sdkInt'),
      supportsScreenshot: raw['supportsScreenshot'] == true,
      screenWidthPx: readInt('screenWidthPx'),
      screenHeightPx: readInt('screenHeightPx'),
      density: readDouble('density', 1.0),
      screenOn: raw['screenOn'] != false,
      deviceLocked: raw['deviceLocked'] == true,
      foregroundPackage: (raw['foregroundPackage'] as String?)?.trim() ?? '',
      foregroundClass: (raw['foregroundClass'] as String?)?.trim() ?? '',
      emergencyStopped: raw['emergencyStopped'] == true,
      emergencyStopReason: (raw['emergencyStopReason'] as String?)?.trim(),
    );
  }

  final bool accessibilityEnabled;
  final bool serviceConnected;
  final bool? isAccessibilityTool;
  final bool imeAvailable;
  final bool hasInputConnection;
  final int serviceFlags;
  final int serviceCapabilities;
  final int windowCount;
  final String windowsSummary;
  final int sdkInt;
  final bool supportsScreenshot;
  final int screenWidthPx;
  final int screenHeightPx;
  final double density;
  final bool screenOn;
  final bool deviceLocked;
  final String foregroundPackage;
  final String foregroundClass;
  final bool emergencyStopped;
  final String? emergencyStopReason;

  bool get isReady => accessibilityEnabled && serviceConnected;
  bool get isInteractiveUnlocked => screenOn && !deviceLocked;
}

/// Platform backend contract for Phone Use (Tier 1 `AccessibilityService`,
/// future Tier 2 Shizuku/Wireless ADB, or deterministic unit-test fakes).
abstract interface class PhoneUseBackend {
  String get backendId;

  Future<PhoneUseStatus> getStatus();
  Future<Map<String, Object?>> inspectUiTree({
    int maxNodes = 160,
    int maxDepth = 18,
  });
  Future<Map<String, Object?>> takeScreenshot({
    int maxWidth = 720,
    int quality = 75,
  });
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
  });
  Future<Map<String, Object?>> swipe({
    int? fromX,
    int? fromY,
    int? toX,
    int? toY,
    String? direction,
    int durationMs = 320,
  });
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
  });
  Future<Map<String, Object?>> waitForWindow({
    String? targetPackage,
    String? waitForChangeFrom,
    int timeoutMs = 3000,
    int settleMs = 250,
  });
  Future<Map<String, Object?>> globalAction(String action);
  Future<Map<String, Object?>> listApps({String? query, int limit = 60});
  Future<Map<String, Object?>> openApp({String? packageName, String? appName});
  Future<void> showOverlay({
    String label = 'PU Active',
    int autoHideMs = 14000,
  });
  Future<void> hideOverlay();
  Future<void> triggerEmergencyStop(String reason);
  Future<void> resetEmergencyStop();
  Future<bool> openAccessibilitySettings();
  Future<bool> openAppDetailsSettings();
  void setEmergencyStopHandler(void Function(String reason)? handler);
}

/// Default Android Tier-1 [PhoneUseBackend] communicating with
/// `PolyglotPhoneUseService` via `MainActivity`'s `phone_use` MethodChannel.
final class MethodChannelPhoneUseBackend implements PhoneUseBackend {
  MethodChannelPhoneUseBackend({
    MethodChannel? channel,
  }) : _channel =
           channel ??
           const MethodChannel('dev.polyglot.polyglot_mobile/phone_use') {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  final MethodChannel _channel;
  void Function(String reason)? _onEmergencyStop;

  @override
  String get backendId => 'android-accessibility-v1';

  Future<Object?> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onEmergencyStop') {
      final args = call.arguments;
      final reason = args is Map
          ? (args['reason']?.toString().trim() ?? 'Emergency STOP tapped')
          : 'Emergency STOP tapped';
      _onEmergencyStop?.call(reason);
    }
    return null;
  }

  @override
  void setEmergencyStopHandler(void Function(String reason)? handler) {
    _onEmergencyStop = handler;
  }

  Future<Map<String, Object?>> _invokeMap(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(method, args);
      if (raw is Map<Object?, Object?>) {
        return raw.map((k, v) => MapEntry(k.toString(), _normalizeValue(v)));
      }
      return <String, Object?>{
        'ok': false,
        'error': 'Unexpected native response for $method',
      };
    } on MissingPluginException {
      return const <String, Object?>{
        'ok': false,
        'error': 'Phone Use native channel is only available on Android.',
      };
    } on PlatformException catch (err) {
      return <String, Object?>{
        'ok': false,
        'error': err.message ?? 'Native Phone Use error (${err.code})',
      };
    }
  }

  static Object? _normalizeValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      return value.map((k, v) => MapEntry(k.toString(), _normalizeValue(v)));
    }
    if (value is List<Object?>) {
      return value.map(_normalizeValue).toList(growable: false);
    }
    return value;
  }

  @override
  Future<PhoneUseStatus> getStatus() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getStatus');
      if (raw is Map<Object?, Object?>) {
        return PhoneUseStatus.fromMap(raw);
      }
    } catch (_) {
      // Non-Android / unit test fallback.
    }
    return const PhoneUseStatus();
  }

  @override
  Future<Map<String, Object?>> inspectUiTree({
    int maxNodes = 160,
    int maxDepth = 18,
  }) => _invokeMap('inspectUiTree', <String, Object?>{
    'maxNodes': maxNodes,
    'maxDepth': maxDepth,
  });

  @override
  Future<Map<String, Object?>> takeScreenshot({
    int maxWidth = 720,
    int quality = 75,
  }) => _invokeMap('takeScreenshot', <String, Object?>{
    'maxWidth': maxWidth,
    'quality': quality,
  });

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
  }) => _invokeMap('click', <String, Object?>{
    'elementId': ?elementId,
    'viewId': ?viewId,
    'text': ?text,
    'desc': ?desc,
    'contains': ?contains,
    if (index != 0) 'index': index,
    'x': ?x,
    'y': ?y,
    'normX': ?normX,
    'normY': ?normY,
    'longPress': longPress,
  });

  @override
  Future<Map<String, Object?>> swipe({
    int? fromX,
    int? fromY,
    int? toX,
    int? toY,
    String? direction,
    int durationMs = 320,
  }) => _invokeMap('swipe', <String, Object?>{
    'fromX': ?fromX,
    'fromY': ?fromY,
    'toX': ?toX,
    'toY': ?toY,
    'direction': ?direction,
    'durationMs': durationMs,
  });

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
  }) => _invokeMap('typeText', <String, Object?>{
    'text': text,
    'elementId': ?elementId,
    'viewId': ?viewId,
    'targetText': ?targetText,
    'desc': ?desc,
    'contains': ?contains,
    if (index != 0) 'index': index,
    'clearFirst': clearFirst,
    'submit': submit,
  });

  @override
  Future<Map<String, Object?>> waitForWindow({
    String? targetPackage,
    String? waitForChangeFrom,
    int timeoutMs = 3000,
    int settleMs = 250,
  }) => _invokeMap('waitForWindow', <String, Object?>{
    'targetPackage': ?targetPackage,
    'waitForChangeFrom': ?waitForChangeFrom,
    'timeoutMs': timeoutMs,
    'settleMs': settleMs,
  });

  @override
  Future<Map<String, Object?>> globalAction(String action) =>
      _invokeMap('globalAction', <String, Object?>{'action': action});

  @override
  Future<Map<String, Object?>> listApps({String? query, int limit = 60}) =>
      _invokeMap('listApps', <String, Object?>{
        'query': ?query,
        'limit': limit,
      });

  @override
  Future<Map<String, Object?>> openApp({
    String? packageName,
    String? appName,
  }) => _invokeMap('openApp', <String, Object?>{
    'packageName': ?packageName,
    'appName': ?appName,
  });

  @override
  Future<void> showOverlay({
    String label = 'PU Active',
    int autoHideMs = 14000,
  }) async {
    try {
      await _channel.invokeMethod<Object?>('showOverlay', <String, Object?>{
        'label': label,
        'autoHideMs': autoHideMs,
      });
    } catch (_) {}
  }

  @override
  Future<void> hideOverlay() async {
    try {
      await _channel.invokeMethod<Object?>('hideOverlay');
    } catch (_) {}
  }

  @override
  Future<void> triggerEmergencyStop(String reason) async {
    try {
      await _channel.invokeMethod<Object?>(
        'triggerEmergencyStop',
        <String, Object?>{'reason': reason},
      );
    } catch (_) {}
  }

  @override
  Future<void> resetEmergencyStop() async {
    try {
      await _channel.invokeMethod<Object?>('resetEmergencyStop');
    } catch (_) {}
  }

  @override
  Future<bool> openAccessibilitySettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openAccessibilitySettings')) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openAppDetailsSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openAppDetailsSettings')) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

