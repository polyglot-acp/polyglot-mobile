import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';

final class _FakePhoneUseBackend implements PhoneUseBackend {
  PhoneUseStatus status = const PhoneUseStatus(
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
    return <String, Object?>{
      'ok': true,
      'packageName': resolvedPkg,
    };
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

final class _MinimalMcpDelegate implements PdaMcpDelegate {
  @override
  String get appVersion => '0.1.0';
  @override
  bool get isHubConnected => false;
  @override
  String get localDeviceName => 'Test Phone';
  @override
  String get localWorkspacesDir => '/tmp';
  @override
  bool get showChainOfThought => true;
  @override
  String get uiMode => 'room';
  @override
  bool showChainOfThoughtForSession(String? sessionId) => showChainOfThought;
  @override
  List<HubNodeInfo> get allNodes => const <HubNodeInfo>[];
  @override
  HubNodeInfo? get localNode => null;
  @override
  Map<String, LocalSessionRecord> get localSessionRecords =>
      const <String, LocalSessionRecord>{};
  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) => null;
  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      const <Map<String, Object?>>[];
  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {}
  @override
  Future<void> addLocalProject({required String rootPath, String? name}) async {}
  @override
  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    bool bypassPermissions = false,
  }) => throw UnimplementedError();
  @override
  Future<void> deleteLocalSession(String sessionId) async {}
  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) async {}
  @override
  Future<void> setShowChainOfThought(bool visible) async {}
  @override
  Future<void> setSessionShowChainOfThought(
    String sessionId,
    bool visible,
  ) async {}
  @override
  Future<void> clearSessionShowChainOfThought(String sessionId) async {}
  @override
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool? showCot,
    bool force = false,
  }) async => <String, Object?>{
    'ok': true,
    'applied': true,
    'currentMode': mode,
    'showCot': showCot ?? (mode == 'studio'),
  };
  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  }) async {}
  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async => null;
  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async => PdaMcpToolResult.error(503, 'offline');
  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async => null;
}

Future<Map<String, Object?>> _postRpc({
  required int port,
  required String token,
  required String path,
  required Map<String, Object?> body,
}) async {
  final prevOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  final client = HttpClient();
  try {
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    final text = await utf8.decoder.bind(resp).join();
    return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
  } finally {
    client.close(force: true);
    HttpOverrides.global = prevOverrides;
  }
}

void main() {
  group('PhoneUseService guardrails', () {
    test('blocks sensitive apps & WeChat Pay while permitting normal chat and back/home escape', () async {
      final backend = _FakePhoneUseBackend();
      final pu = PhoneUseService(backend: backend, initialEnabled: true);
      addTearDown(pu.dispose);

      // Alipay is hard-blocked.
      backend.status = const PhoneUseStatus(
        accessibilityEnabled: true,
        serviceConnected: true,
        foregroundPackage: 'com.eg.android.AlipayGphone',
        foregroundClass: 'com.alipay.mobile.quinox.LauncherActivity',
      );
      final alipayRead = await pu.mcpInspectUiTree();
      expect(alipayRead['ok'], isFalse);
      expect(alipayRead['error'].toString(), contains('sensitiveAppDenylist'));
      expect(backend.calls, isEmpty);

      // Escaping a blocked app with `back` or `home` is allowed!
      final backRes = await pu.mcpKey('back');
      expect(backRes['ok'], isTrue);

      // Launching Alipay by appName is also blocked before openApp executes.
      final openAlipay = await pu.mcpOpenApp(appName: 'Alipay');
      expect(openAlipay['ok'], isFalse);
      expect(backend.calls.where((c) => c.startsWith('openApp')), isEmpty);

      // WeChat Pay activity is blocked, whereas normal WeChat chat is allowed.
      backend.status = const PhoneUseStatus(
        accessibilityEnabled: true,
        serviceConnected: true,
        foregroundPackage: 'com.tencent.mm',
        foregroundClass: 'com.tencent.mm.plugin.wallet.balance.ui.WalletBalanceUI',
      );
      final wxPay = await pu.mcpClick(x: 100, y: 200);
      expect(wxPay['ok'], isFalse);
      expect(wxPay['error'].toString(), contains('WeChat payment'));

      backend.status = const PhoneUseStatus(
        accessibilityEnabled: true,
        serviceConnected: true,
        foregroundPackage: 'com.tencent.mm',
        foregroundClass: 'com.tencent.mm.ui.LauncherUI',
      );
      final wxChat = await pu.mcpInspectUiTree();
      expect(wxChat['ok'], isTrue);
      expect(wxChat['xpiaWarning'], PhoneUseService.xpiaWarningBanner);
    });

    test('floating overlay Kill-Switch halts all PU calls until manually resumed', () async {
      final backend = _FakePhoneUseBackend();
      final pu = PhoneUseService(backend: backend, initialEnabled: true);
      addTearDown(pu.dispose);

      expect((await pu.mcpClick(elementId: 'e1'))['ok'], isTrue);
      expect(backend.overlayShown, isTrue);

      backend.simulateOverlayStop('STOP button tapped');
      expect(pu.isEmergencyStopped, isTrue);

      final blocked = await pu.mcpClick(elementId: 'e1');
      expect(blocked['ok'], isFalse);
      expect(blocked['error'].toString(), contains('Kill-Switch'));

      await pu.resumeFromEmergencyStop();
      expect(pu.isEmergencyStopped, isFalse);
      expect((await pu.mcpClick(elementId: 'e1'))['ok'], isTrue);
    });
  });

  group('PdaMcpServer /pu integration', () {
    test('exposes polyglot_phone_use only when enabled and returns native MCP image block', () async {
      final backend = _FakePhoneUseBackend();
      final pu = PhoneUseService(backend: backend, initialEnabled: false);
      final server = PdaMcpServer(
        delegate: _MinimalMcpDelegate(),
        phoneUseService: pu,
      );
      await server.ensureStarted();
      addTearDown(() async {
        await server.close();
        pu.dispose();
      });

      // Opt-in disabled -> not injected into mcpServersForSession.
      final disabledServers = server.mcpServersForSession('s-1');
      expect(
        disabledServers.map((s) => s['name']),
        <String>['polyglot_app', 'polyglot_plan'],
      );

      // Enable -> injected with /pu URL.
      pu.setEnabled(true);
      final enabledServers = server.mcpServersForSession('s-1');
      expect(
        enabledServers.map((s) => s['name']),
        <String>['polyglot_app', 'polyglot_plan', 'polyglot_phone_use'],
      );

      final port = server.port!;
      final token = server.authTokenForTesting!;

      final listResp = await _postRpc(
        port: port,
        token: token,
        path: '/pu',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        },
      );
      final tools =
          ((listResp['result']! as Map)['tools']! as List)
              .map((t) => (t as Map)['name'])
              .toList();
      expect(tools, hasLength(10));
      expect(tools.first, 'pu_batch');
      expect(
        tools,
        containsAll(<String>[
          'pu_batch',
          'pu_status',
          'pu_ui_tree',
          'pu_screenshot',
          'pu_click',
          'pu_open_app',
        ]),
      );

      // Screenshot returns JSON metadata text block + native image block.
      final shotResp = await _postRpc(
        port: port,
        token: token,
        path: '/pu',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'pu_screenshot',
            'arguments': <String, Object?>{'maxWidth': 720},
          },
        },
      );
      final result = (shotResp['result']! as Map).cast<String, Object?>();
      expect(result['isError'], isFalse);
      final content = (result['content']! as List)
          .cast<Map<Object?, Object?>>();
      expect(content, hasLength(2));
      expect(content[0]['type'], 'text');
      final metaJson =
          jsonDecode(content[0]['text']! as String) as Map<String, Object?>;
      expect(metaJson['xpiaWarning'], PhoneUseService.xpiaWarningBanner);
      expect(metaJson.containsKey('base64'), isFalse);
      expect(content[1]['type'], 'image');
      expect(content[1]['mimeType'], 'image/jpeg');
      expect((content[1]['data'] as String).isNotEmpty, isTrue);
    });

    test('pu_batch executes calculator sequence in one MCP call with selectors and uiTree', () async {
      final backend = _FakePhoneUseBackend();
      final sleeps = <Duration>[];
      final pu = PhoneUseService(
        backend: backend,
        initialEnabled: true,
        sleep: (d) async => sleeps.add(d),
      );
      final server = PdaMcpServer(
        delegate: _MinimalMcpDelegate(),
        phoneUseService: pu,
      );
      await server.ensureStarted();
      addTearDown(() async {
        await server.close();
        pu.dispose();
      });

      final batchResp = await _postRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/pu',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'pu_batch',
            'arguments': <String, Object?>{
              'steps': <Map<String, Object?>>[
                <String, Object?>{'op': 'open_app', 'appName': 'Calculator'},
                <String, Object?>{'op': 'click', 'viewId': 'digit_4'},
                <String, Object?>{'op': 'click', 'text': '2'},
                <String, Object?>{'op': 'click', 'desc': 'Multiply'},
                <String, Object?>{'op': 'click', 'contains': '9'},
                <String, Object?>{'op': 'click', 'viewId': 'digit_9'},
                <String, Object?>{'op': 'click', 'viewId': 'eq'},
              ],
            },
          },
        },
      );

      final rpcResult = (batchResp['result']! as Map).cast<String, Object?>();
      expect(rpcResult['isError'], isFalse);
      final content = (rpcResult['content']! as List)
          .cast<Map<Object?, Object?>>();
      final payload =
          jsonDecode(content.first['text']! as String) as Map<String, Object?>;

      expect(payload['ok'], isTrue);
      expect(payload['completedSteps'], 7);
      expect(payload['totalSteps'], 7);
      expect(payload['xpiaWarning'], PhoneUseService.xpiaWarningBanner);
      final uiTree = (payload['uiTree']! as Map).cast<String, Object?>();
      expect(uiTree['foregroundPackage'], 'com.coloros.calculator');

      expect(backend.clickArgs, hasLength(6));
      expect(backend.clickArgs[0]['viewId'], 'digit_4');
      expect(backend.clickArgs[1]['text'], '2');
      expect(backend.clickArgs[2]['desc'], 'Multiply');
      expect(backend.clickArgs[3]['contains'], '9');
      // 5 inter-step sleeps between the 6 consecutive clicks (open_app uses waitForWindow).
      expect(sleeps, List<Duration>.filled(5, const Duration(milliseconds: 100)));
      expect(
        backend.waitArgs.first['targetPackage'],
        'com.coloros.calculator',
      );
    });
  });

  group('PhoneUseService Tier-1 v2 (batch guards, selectors, submit, returnUiTree)', () {
    test('pu_batch enforces Kill-Switch, unexpected window change, sensitive app landing, and step cap', () async {
      // 1. Step cap (> 20) rejected before touching backend.
      final capBackend = _FakePhoneUseBackend();
      final capPu = PhoneUseService(
        backend: capBackend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(capPu.dispose);
      final tooMany = await capPu.mcpBatch(
        steps: List<Map<String, Object?>>.generate(
          21,
          (_) => const <String, Object?>{'op': 'wait', 'ms': 0},
        ),
      );
      expect(tooMany['ok'], isFalse);
      expect(tooMany['error'].toString(), contains('at most 20'));
      expect(capBackend.calls, isEmpty);

      // 2. Mid-batch Kill-Switch stops before step 1 and withholds uiTree.
      final ksBackend = _FakePhoneUseBackend();
      ksBackend.onClickHook = (idx) {
        if (idx == 0) ksBackend.simulateOverlayStop('STOP button tapped');
      };
      final ksPu = PhoneUseService(
        backend: ksBackend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(ksPu.dispose);
      final ksRes = await ksPu.mcpBatch(
        steps: const <Map<String, Object?>>[
          <String, Object?>{'op': 'click', 'text': 'First'},
          <String, Object?>{'op': 'click', 'text': 'Second'},
        ],
      );
      expect(ksRes['ok'], isFalse);
      expect(ksRes['stoppedReason'], 'emergency_stop');
      expect(ksRes['stoppedAtStep'], 1);
      expect(ksRes['uiTreeBlocked'], isTrue);
      expect(ksRes.containsKey('uiTree'), isFalse);
      expect(ksBackend.clickArgs, hasLength(1));

      // 3. Unexpected app switch halts next step and attaches current uiTree for recovery.
      final winBackend = _FakePhoneUseBackend();
      winBackend.onClickHook = (idx) {
        if (idx == 0) {
          winBackend.status = const PhoneUseStatus(
            accessibilityEnabled: true,
            serviceConnected: true,
            foregroundPackage: 'com.example.adpopup',
            foregroundClass: 'com.example.adpopup.AdActivity',
          );
        }
      };
      final winPu = PhoneUseService(
        backend: winBackend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(winPu.dispose);
      final winRes = await winPu.mcpBatch(
        steps: const <Map<String, Object?>>[
          <String, Object?>{'op': 'click', 'text': 'Open Item'},
          <String, Object?>{'op': 'click', 'text': 'Confirm'},
        ],
      );
      expect(winRes['ok'], isFalse);
      expect(winRes['stoppedReason'], 'window_changed');
      expect(winRes['stoppedAtStep'], 1);
      expect(winRes['uiTree'], isA<Map<String, Object?>>());
      expect(winBackend.clickArgs, hasLength(1));

      // 4. Landing in a sensitive app mid-batch halts and NEVER leaks uiTree.
      final sensBackend = _FakePhoneUseBackend();
      sensBackend.onClickHook = (idx) {
        if (idx == 0) {
          sensBackend.status = const PhoneUseStatus(
            accessibilityEnabled: true,
            serviceConnected: true,
            foregroundPackage: 'com.eg.android.AlipayGphone',
            foregroundClass: 'com.alipay.mobile.quinox.LauncherActivity',
          );
        }
      };
      final sensPu = PhoneUseService(
        backend: sensBackend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(sensPu.dispose);
      final sensRes = await sensPu.mcpBatch(
        steps: const <Map<String, Object?>>[
          <String, Object?>{'op': 'click', 'text': 'Pay'},
          <String, Object?>{'op': 'click', 'text': 'Next'},
        ],
      );
      expect(sensRes['ok'], isFalse);
      expect(sensRes['stoppedReason'], 'sensitive_app_blocked');
      expect(sensRes['uiTreeBlocked'], isTrue);
      expect(sensRes.containsKey('uiTree'), isFalse);
      expect(sensBackend.calls.contains('inspectUiTree'), isFalse);
    });

    test('pu_type forwards live selectors + submit:true and pu_open_app returns post-settle uiTree safely', () async {
      final backend = _FakePhoneUseBackend();
      final pu = PhoneUseService(
        backend: backend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(pu.dispose);

      final typeRes = await pu.mcpTypeText(
        text: 'secret-search-query',
        viewId: 'search_src_text',
        submit: true,
        returnUiTree: true,
      );
      expect(typeRes['ok'], isTrue);
      expect(typeRes['submitted'], isTrue);
      expect(typeRes['uiTree'], isA<Map<String, Object?>>());
      expect(typeRes['xpiaWarning'], PhoneUseService.xpiaWarningBanner);
      expect(backend.typeArgs.single['viewId'], 'search_src_text');
      expect(backend.typeArgs.single['submit'], isTrue);
      // Privacy check: raw typed text must never appear in audit logs.
      expect(
        pu.auditLog.any((e) => e.summary.contains('secret-search-query')),
        isFalse,
      );

      // pu_open_app defaults returnUiTree: true and waits for target package.
      final openRes = await pu.mcpOpenApp(packageName: 'com.coloros.calculator');
      expect(openRes['ok'], isTrue);
      expect(openRes['windowMatched'], isTrue);
      expect(openRes['uiTree'], isA<Map<String, Object?>>());
      expect(backend.waitArgs.last['targetPackage'], 'com.coloros.calculator');
      expect(backend.waitArgs.last['settleMs'], 450);

      // If an app launch lands on a sensitive WeChat Pay activity, uiTree is withheld.
      backend.onOpenAppHook = (_) {
        backend.status = const PhoneUseStatus(
          accessibilityEnabled: true,
          serviceConnected: true,
          foregroundPackage: 'com.tencent.mm',
          foregroundClass: 'com.tencent.mm.plugin.wallet.ui.WalletUI',
        );
      };
      final wxRes = await pu.mcpOpenApp(packageName: 'com.tencent.mm');
      expect(wxRes['ok'], isTrue);
      expect(wxRes['uiTreeBlocked'], isTrue);
      expect(wxRes.containsKey('uiTree'), isFalse);
    });

    test('screenOn/deviceLocked fast-fails UI actions and halts pu_batch mid-flight while allowing pu_status and pu_list_apps', () async {
      final backend = _FakePhoneUseBackend();
      backend.status = const PhoneUseStatus(
        accessibilityEnabled: true,
        serviceConnected: true,
        screenOn: false,
        deviceLocked: true,
        // Stale foreground package cached prior to screen-off!
        foregroundPackage: 'com.example.notes',
        foregroundClass: 'com.example.notes.MainActivity',
      );
      final pu = PhoneUseService(
        backend: backend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      addTearDown(pu.dispose);

      // pu_status reports screenOn/deviceLocked and ready=false.
      final st = await pu.mcpStatus();
      expect(st['ok'], isTrue);
      expect(st['screenOn'], isFalse);
      expect(st['deviceLocked'], isTrue);
      expect(st['ready'], isFalse);
      expect(st['lockReason'].toString(), contains('unlock'));

      // pu_list_apps stays allowed for metadata discovery.
      expect((await pu.mcpListApps())['ok'], isTrue);

      // pu_open_app, pu_click, pu_ui_tree, pu_batch fast-fail without calling backend actions or waitForWindow.
      final openRes = await pu.mcpOpenApp(packageName: 'com.coloros.calculator');
      expect(openRes['ok'], isFalse);
      expect(openRes['errorCode'], 'device_locked');
      expect(openRes['screenOn'], isFalse);
      expect(openRes['deviceLocked'], isTrue);

      final clickRes = await pu.mcpClick(text: 'OK');
      expect(clickRes['ok'], isFalse);
      expect(clickRes['errorCode'], 'device_locked');

      final treeRes = await pu.mcpInspectUiTree();
      expect(treeRes['ok'], isFalse);
      expect(treeRes['errorCode'], 'device_locked');

      final batchBlocked = await pu.mcpBatch(
        steps: const <Map<String, Object?>>[
          <String, Object?>{'op': 'click', 'text': 'OK'},
        ],
      );
      expect(batchBlocked['ok'], isFalse);
      expect(batchBlocked['errorCode'], 'device_locked');
      expect(backend.waitArgs, isEmpty);
      expect(backend.clickArgs, isEmpty);
      expect(backend.calls.where((c) => c.startsWith('openApp')), isEmpty);

      // Mid-batch power button lock halts before next step and withholds uiTree.
      backend.status = const PhoneUseStatus(
        accessibilityEnabled: true,
        serviceConnected: true,
        screenOn: true,
        deviceLocked: false,
        foregroundPackage: 'com.example.notes',
        foregroundClass: 'com.example.notes.MainActivity',
      );
      backend.onClickHook = (idx) {
        if (idx == 0) {
          backend.status = const PhoneUseStatus(
            accessibilityEnabled: true,
            serviceConnected: true,
            screenOn: false,
            deviceLocked: true,
            foregroundPackage: 'com.example.notes',
            foregroundClass: 'com.example.notes.MainActivity',
          );
        }
      };
      final midBatch = await pu.mcpBatch(
        steps: const <Map<String, Object?>>[
          <String, Object?>{'op': 'click', 'text': 'Step 1'},
          <String, Object?>{'op': 'click', 'text': 'Step 2'},
        ],
      );
      expect(midBatch['ok'], isFalse);
      expect(midBatch['stoppedReason'], 'device_locked');
      expect(midBatch['stoppedAtStep'], 1);
      expect(midBatch['uiTreeBlocked'], isTrue);
      expect(midBatch.containsKey('uiTree'), isFalse);
      expect(backend.clickArgs, hasLength(1));
    });

    test('pu_click and pu_batch forward normalized normX/normY coordinates over /pu MCP', () async {
      final backend = _FakePhoneUseBackend();
      final pu = PhoneUseService(
        backend: backend,
        initialEnabled: true,
        sleep: (_) async {},
      );
      final server = PdaMcpServer(
        delegate: _MinimalMcpDelegate(),
        phoneUseService: pu,
      );
      await server.ensureStarted();
      addTearDown(() async {
        await server.close();
        pu.dispose();
      });

      final clickResp = await _postRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/pu',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 41,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'pu_click',
            'arguments': <String, Object?>{'normX': 0.88, 'normY': 0.08},
          },
        },
      );
      expect((clickResp['result']! as Map)['isError'], isFalse);
      expect(backend.clickArgs.single['normX'], closeTo(0.88, 1e-6));
      expect(backend.clickArgs.single['normY'], closeTo(0.08, 1e-6));

      final batchResp = await _postRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/pu',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 42,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'pu_batch',
            'arguments': <String, Object?>{
              'returnUiTree': false,
              'steps': <Map<String, Object?>>[
                <String, Object?>{'op': 'click', 'normX': 0.5, 'normY': 0.15},
              ],
            },
          },
        },
      );
      expect((batchResp['result']! as Map)['isError'], isFalse);
      expect(backend.clickArgs.last['normX'], closeTo(0.5, 1e-6));
      expect(backend.clickArgs.last['normY'], closeTo(0.15, 1e-6));
    });
  });

  group('LocalAcpdService one-shot idle session.disconnect timer', () {
    testWidgets(
      'disconnects warm idle local session once after timeout and cancels on new activity',
      (tester) async {
        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        final service = LocalAcpdService(
          idleDisconnectTimeout: const Duration(minutes: 10),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            status: 'online',
          ),
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.promptSend) {
              events.add(<String, Object?>{
                'type': HubMessageType.ack,
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': const <String, Object?>{'ok': true},
              });
            }
          },
          testEngineEvents: events.stream,
        );

        // Send a prompt so s-1 becomes warm & active.
        await service.sendPrompt(sessionId: 's-1', prompt: 'hello');
        await tester.pump();

        // Turn transitions to idle -> arms one-shot 10m timer.
        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 's-1',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          },
        });
        await tester.pump();

        // Advance 9 minutes -> not disconnected yet.
        await tester.pump(const Duration(minutes: 9));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // New prompt arrives at 9m -> cancels prior timer!
        await service.sendPrompt(sessionId: 's-1', prompt: 'follow up');
        await tester.pump(const Duration(minutes: 5));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // Turn finishes -> arms fresh 10m one-shot timer.
        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 's-1',
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          },
        });
        await tester.pump();

        // Advance 10 minutes -> fires session.disconnect(evict: false) exactly once!
        await tester.pump(const Duration(minutes: 10));
        final disconnects = sent
            .where((e) => e.type == LocalHubMessageType.sessionDisconnect)
            .toList();
        expect(disconnects, hasLength(1));
        expect(disconnects.single.payload['sessionId'], 's-1');
        expect(disconnects.single.payload['evict'], isFalse);

        // Advance another 30 minutes -> strictly one-shot, never fires again.
        await tester.pump(const Duration(minutes: 30));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
        );

        service.dispose();
        await events.close();
      },
    );
  });

  group('PhoneUseService detailed diagnostics logging', () {
    test(
      'surfaces window diagnostics & isAccessibilityTool in pu_status/pu_ui_tree and redacts raw typed text',
      () async {
        PdaDiagnosticsLog.instance.clear();
        final backend = _FakePhoneUseBackend()
          ..status = PhoneUseStatus.fromMap(<Object?, Object?>{
            'accessibilityEnabled': true,
            'serviceConnected': true,
            'isAccessibilityTool': true,
            'serviceFlags': 0x73,
            'serviceCapabilities': 0x3b,
            'windowCount': 3,
            'windowsSummary':
                'w#12(TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0, active/focused/activeRoot); '
                'w#3(TYPE_SYSTEM, pkg=com.android.systemui, root=FrameLayout, childCount=2)',
            'sdkInt': 35,
            'supportsScreenshot': true,
            'screenWidthPx': 1264,
            'screenHeightPx': 2780,
            'density': 3.0,
            'screenOn': true,
            'deviceLocked': false,
            'foregroundPackage': 'com.tencent.mm',
            'foregroundClass': 'com.tencent.mm.ui.LauncherUI',
          })
          ..uiTreeResponseOverride = <String, Object?>{
            'ok': true,
            'foregroundPackage': 'com.tencent.mm',
            'foregroundClass': 'com.tencent.mm.ui.LauncherUI',
            'nodeCount': 0,
            'rootChildCount': 0,
            'windowCount': 3,
            'selectedWindowSource': 'rootInActiveWindow',
            'isAccessibilityTool': true,
            'elapsedMs': 18,
            'diagnosticsHint':
                'Empty accessibility tree (fg=com.tencent.mm, rootChildCount=0, isAccessibilityTool=true, '
                'windows=3: [w#12(TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0)])',
            'nodes': const <Object?>[],
          }
          ..typeTextResponseOverride = <String, Object?>{
            'ok': true,
            'charactersWritten': 11,
            'clearFirst': false,
            'targetClass': 'EditText',
            'targetViewId': 'chat_input',
            'beforeLength': 0,
            'afterLength': 0,
            'verified': false,
            'verifyWarning':
                'ACTION_SET_TEXT returned true but refreshed field length was 0 (expected >= 11).',
            'elapsedMs': 9,
          };

        final pu = PhoneUseService(backend: backend)..setEnabled(true);
        addTearDown(pu.dispose);

        final statusResp = await pu.mcpStatus();
        expect(statusResp['isAccessibilityTool'], isTrue);
        expect(statusResp['windowCount'], 3);
        expect(
          statusResp['windowsSummary'],
          contains('TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0'),
        );

        final treeResp = await pu.mcpInspectUiTree();
        expect(treeResp['nodeCount'], 0);

        const secretMsg = 'super_secret_chat_msg';
        await pu.mcpTypeText(text: secretMsg);

        final puLogs = PdaDiagnosticsLog.instance.filtered(category: 'pu');
        expect(puLogs.length, greaterThanOrEqualTo(3));

        final emptyTreeLog = puLogs.firstWhere(
          (e) => e.message.contains('[pu_ui_tree]'),
        );
        expect(emptyTreeLog.level, PdaLogLevel.warn);
        expect(
          emptyTreeLog.detail,
          contains('w#12(TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0)'),
        );

        final typeLog = puLogs.firstWhere(
          (e) => e.message.contains('[pu_type]'),
        );
        expect(typeLog.level, PdaLogLevel.warn);
        expect(typeLog.message, contains('len=0->0'));
        expect(typeLog.message, contains('verified=false'));
        expect(typeLog.message, isNot(contains(secretMsg)));
        expect(typeLog.detail, isNot(contains(secretMsg)));
      },
    );

    test(
      'returnScreenshot writes bounded rotating screenshotPath, omits local base64 bloat, preserves remote inline bytes, and honors sensitive-app guards',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pu_shot_cache_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final backend = _FakePhoneUseBackend();
        final pu = PhoneUseService(
          backend: backend,
          initialEnabled: true,
          sleep: (_) async {},
          screenshotDirProvider: () => tempDir.path,
        );
        final server = PdaMcpServer(
          delegate: _MinimalMcpDelegate(),
          phoneUseService: pu,
        );
        await server.ensureStarted();
        addTearDown(() async {
          await server.close();
          pu.dispose();
        });

        // 1. Local /pu action with returnScreenshot:true -> screenshotPath written,
        //    no redundant base64 MCP image block.
        final clickResp = await _postRpc(
          port: server.port!,
          token: server.authTokenForTesting!,
          path: '/pu',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 101,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'pu_click',
              'arguments': <String, Object?>{
                'normX': 0.5,
                'normY': 0.5,
                'returnScreenshot': true,
              },
            },
          },
        );
        final clickRpc = (clickResp['result']! as Map).cast<String, Object?>();
        expect(clickRpc['isError'], isFalse);
        final clickContent = (clickRpc['content']! as List)
            .cast<Map<Object?, Object?>>();
        expect(clickContent, hasLength(1));
        final clickPayload =
            jsonDecode(clickContent.first['text']! as String)
                as Map<String, Object?>;
        expect(clickPayload['xpiaWarning'], PhoneUseService.xpiaWarningBanner);
        final shotPath = clickPayload['screenshotPath'] as String?;
        expect(shotPath, isNotNull);
        expect(File(shotPath!).existsSync(), isTrue);
        expect(
          File(shotPath).readAsBytesSync(),
          const <int>[0xFF, 0xD8, 0xFF, 0xD9],
        );

        // 2. Rotating cache stays bounded at <= maxCachedScreenshots (6 files).
        for (var i = 0; i < 8; i++) {
          final batchRes = await pu.mcpBatch(
            returnUiTree: false,
            returnScreenshot: true,
            steps: const <Map<String, Object?>>[
              <String, Object?>{'op': 'click', 'normX': 0.25, 'normY': 0.25},
            ],
          );
          expect(batchRes['ok'], isTrue);
          expect(batchRes['screenshotPath'], isA<String>());
          expect(batchRes.containsKey(PhoneUseService.imageBase64Key), isFalse);
        }
        final cacheDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}${PhoneUseService.screenshotCacheSubdir}',
        );
        expect(cacheDir.existsSync(), isTrue);
        expect(
          cacheDir.listSync().whereType<File>().length,
          PhoneUseService.maxCachedScreenshots,
        );

        // 3. pu_screenshot(inlineImage: false) over local /pu omits image block
        //    while returning screenshotPath.
        final shotOnlyResp = await _postRpc(
          port: server.port!,
          token: server.authTokenForTesting!,
          path: '/pu',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 102,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'pu_screenshot',
              'arguments': <String, Object?>{'inlineImage': false},
            },
          },
        );
        final shotOnlyContent =
            ((shotOnlyResp['result']! as Map)['content']! as List)
                .cast<Map<Object?, Object?>>();
        expect(shotOnlyContent, hasLength(1));
        final shotOnlyMeta =
            jsonDecode(shotOnlyContent.first['text']! as String)
                as Map<String, Object?>;
        expect(shotOnlyMeta['screenshotPath'], isA<String>());

        // 4. Remote Relay executeRemoteMcpTool forces inline image bytes so
        //    remote Desktop callers always receive the image payload.
        final remoteRes = await server.executeRemoteMcpTool(
          toolName: 'pu_click',
          args: const <String, Object?>{
            'normX': 0.4,
            'normY': 0.4,
            'returnScreenshot': true,
          },
        );
        expect(remoteRes, isNotNull);
        expect(remoteRes!.isSuccess, isTrue);
        expect(
          (remoteRes.body[PhoneUseService.imageBase64Key] as String?)
              ?.isNotEmpty,
          isTrue,
        );

        // 5. Sensitive app transition blocks returnScreenshot completely.
        final callsBeforeSensitive = backend.calls
            .where((c) => c == 'takeScreenshot')
            .length;
        backend.onClickHook = (_) {
          backend.status = const PhoneUseStatus(
            accessibilityEnabled: true,
            serviceConnected: true,
            foregroundPackage: 'com.eg.android.AlipayGphone',
            foregroundClass: 'com.alipay.mobile.quinox.LauncherActivity',
          );
        };
        final blockedRes = await pu.mcpClick(
          text: 'Pay',
          returnScreenshot: true,
        );
        expect(blockedRes['screenshotBlocked'], isTrue);
        expect(blockedRes.containsKey('screenshotPath'), isFalse);
        expect(blockedRes.containsKey(PhoneUseService.imageBase64Key), isFalse);
        expect(
          backend.calls.where((c) => c == 'takeScreenshot').length,
          callsBeforeSensitive,
        );
      },
    );

    test(
      'pu_status surfaces IME readiness and pu_type logs accessibility_ime & clipboard_staged without leaking text',
      () async {
        PdaDiagnosticsLog.instance.clear();
        final backend = _FakePhoneUseBackend()
          ..status = PhoneUseStatus.fromMap(const <Object?, Object?>{
            'accessibilityEnabled': true,
            'serviceConnected': true,
            'isAccessibilityTool': true,
            'imeAvailable': true,
            'hasInputConnection': true,
            'sdkInt': 35,
            'supportsScreenshot': true,
            'screenWidthPx': 1264,
            'screenHeightPx': 2780,
            'density': 3.0,
            'screenOn': true,
            'deviceLocked': false,
            'foregroundPackage': 'com.tencent.mm',
            'foregroundClass': 'com.tencent.mm.ui.LauncherUI',
          });
        final pu = PhoneUseService(backend: backend, initialEnabled: true);
        addTearDown(pu.dispose);

        final st = await pu.mcpStatus();
        expect(st['imeAvailable'], isTrue);
        expect(st['hasInputConnection'], isTrue);

        // Tier-2 Accessibility IME success.
        const secretIme = 'wechat_direct_ime_secret';
        backend.typeTextResponseOverride = const <String, Object?>{
          'ok': true,
          'method': 'accessibility_ime',
          'charactersWritten': 24,
          'submitted': true,
          'imeAction': 'ime_send',
          'elapsedMs': 6,
        };
        final imeRes = await pu.mcpTypeText(text: secretIme, submit: true);
        expect(imeRes['ok'], isTrue);
        expect(imeRes['method'], 'accessibility_ime');

        // Tier-3 Clipboard staged fallback.
        const secretClip = 'wechat_clipboard_staged_secret';
        backend.typeTextResponseOverride = const <String, Object?>{
          'ok': true,
          'method': 'clipboard_staged',
          'clipboardSet': true,
          'pasted': false,
          'charactersWritten': 30,
          'warning': 'No active IME InputConnection; text staged in clipboard.',
          'elapsedMs': 4,
        };
        final clipRes = await pu.mcpTypeText(text: secretClip);
        expect(clipRes['ok'], isTrue);
        expect(clipRes['pasted'], isFalse);

        final puLogs = PdaDiagnosticsLog.instance.filtered(category: 'pu');
        final typeLogs = puLogs
            .where((e) => e.message.contains('[pu_type]'))
            .toList();
        expect(typeLogs, hasLength(2));
        expect(
          typeLogs.any(
            (e) =>
                e.level == PdaLogLevel.info &&
                e.message.contains('via=accessibility_ime'),
          ),
          isTrue,
        );
        expect(
          typeLogs.any(
            (e) =>
                e.level == PdaLogLevel.warn &&
                e.message.contains('via=clipboard_staged') &&
                e.message.contains('pasted=false'),
          ),
          isTrue,
        );
        for (final entry in typeLogs) {
          expect(entry.message, isNot(contains(secretIme)));
          expect(entry.message, isNot(contains(secretClip)));
          expect(entry.detail ?? '', isNot(contains(secretIme)));
          expect(entry.detail ?? '', isNot(contains(secretClip)));
        }
      },
    );
  });
}
