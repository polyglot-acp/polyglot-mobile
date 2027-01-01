import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'support/fake_phone_use_backend.dart';

void main() {
  group('PhoneUseService guardrails', () {
    test('blocks sensitive apps & WeChat Pay while permitting normal chat and back/home escape', () async {
      final backend = FakePhoneUseBackend();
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
      final backend = FakePhoneUseBackend();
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

  group('PhoneUseService Tier-1 v2 (batch guards, selectors, submit, returnUiTree)', () {
    test('pu_batch enforces Kill-Switch, unexpected window change, sensitive app landing, and step cap', () async {
      // 1. Step cap (> 20) rejected before touching backend.
      final capBackend = FakePhoneUseBackend();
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
      final ksBackend = FakePhoneUseBackend();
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
      final winBackend = FakePhoneUseBackend();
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
      final sensBackend = FakePhoneUseBackend();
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
      final backend = FakePhoneUseBackend();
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
      final backend = FakePhoneUseBackend();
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
        final backend = FakePhoneUseBackend()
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
      'pu_status surfaces IME readiness and pu_type logs accessibility_ime & clipboard_staged without leaking text',
      () async {
        PdaDiagnosticsLog.instance.clear();
        final backend = FakePhoneUseBackend()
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
