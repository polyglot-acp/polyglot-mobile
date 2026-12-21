import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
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
    int? x,
    int? y,
    bool longPress = false,
  }) async {
    calls.add('click:${elementId ?? "$x,$y"}');
    return <String, Object?>{'ok': true, 'method': 'accessibility_click'};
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
    bool clearFirst = false,
  }) async {
    calls.add('typeText:${text.length}');
    return <String, Object?>{'ok': true, 'charactersWritten': text.length};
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
    calls.add('openApp:${packageName ?? appName}');
    return <String, Object?>{
      'ok': true,
      'packageName': packageName ?? 'com.example.notes',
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
      expect(tools, hasLength(9));
      expect(tools, containsAll(<String>['pu_status', 'pu_ui_tree', 'pu_screenshot', 'pu_click']));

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
}
