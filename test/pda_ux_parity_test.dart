import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sheets/branch_fanout_sheet.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(Widget home) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      home: home,
    ),
  );
}

void main() {
  group('PdaSettings auto-compact policy', () {
    test('serializes compactionPolicy JSON and round-trips preferences', () {
      const disabled = PdaSettings();
      expect(disabled.autoCompactSummaryLabel, 'Off');
      expect(disabled.toCompactionPolicyJson(), <String, Object?>{
        'postTurnAutoCompact': false,
        'forwardNativeEnv': true,
      });

      final pct = disabled.copyWith(
        autoCompactEnabled: true,
        autoCompactBudgetPercent: 80,
      );
      expect(pct.autoCompactSummaryLabel, 'On · 80%');
      expect(pct.toCompactionPolicyJson(), <String, Object?>{
        'postTurnAutoCompact': true,
        'budgetPercent': 80,
        'forwardNativeEnv': true,
      });

      final tokens = pct.copyWith(
        autoCompactBudgetTokens: 128000,
        clearAutoCompactBudgetPercent: true,
        autoCompactForwardNativeEnv: false,
      );
      expect(tokens.autoCompactSummaryLabel, 'On · 128k');
      expect(tokens.toCompactionPolicyJson(), <String, Object?>{
        'postTurnAutoCompact': true,
        'budgetTokens': 128000,
        'forwardNativeEnv': false,
      });

      final roundTripped = PdaSettings.fromJson(tokens.toJson());
      expect(roundTripped.autoCompactEnabled, isTrue);
      expect(roundTripped.autoCompactBudgetPercent, isNull);
      expect(roundTripped.autoCompactBudgetTokens, 128000);
      expect(roundTripped.autoCompactForwardNativeEnv, isFalse);
    });
  });

  group('Composer shell mode and `/` / `@` trigger parsing', () {
    test('detects, toggles, and strips ! and !! prefixes', () {
      expect(detectComposerShellMode('hello'), PdaComposerShellMode.none);
      expect(
        detectComposerShellMode('! git status'),
        PdaComposerShellMode.shared,
      );
      expect(
        detectComposerShellMode('!! ls -la'),
        PdaComposerShellMode.localOnly,
      );

      expect(toggleComposerShellPrefix('! git status'), '!! git status');
      expect(toggleComposerShellPrefix('!! git status'), '! git status');
      expect(stripComposerShellPrefix('! git status'), 'git status');
      expect(stripComposerShellPrefix('!! ls -la'), 'ls -la');
    });

    test('parses / and @ triggers and suppresses them in shell mode', () {
      final slash = parseComposerTrigger('/com', 4);
      expect(slash, isNotNull);
      expect(slash!.kind, ComposerTriggerKind.slash);
      expect(slash.query, 'com');
      expect(slash.replaceStart, 0);
      expect(slash.replaceEnd, 4);

      expect(parseComposerTrigger('/compact extra', 14), isNull);
      expect(parseComposerTrigger('! /bin/echo hi', 10), isNull);
      expect(parseComposerTrigger('!! cat @file', 12), isNull);

      final at = parseComposerTrigger('check @lib/ui', 13);
      expect(at, isNotNull);
      expect(at!.kind, ComposerTriggerKind.at);
      expect(at.query, 'lib/ui');
      expect(at.replaceStart, 6);
      expect(at.replaceEnd, 13);

      // Email addresses must not trigger `@` mentions.
      expect(parseComposerTrigger('mail user@example.com', 21), isNull);
    });

    test('builds ranked / and @ suggestions', () {
      final slash = buildSlashSuggestions(
        query: 'rev',
        availableCommands: const <HubRemoteCommandSummary>[
          HubRemoteCommandSummary(
            name: 'review',
            description: 'Review current diff',
          ),
        ],
        skills: const <HubRemoteSkillSummary>[
          HubRemoteSkillSummary(
            sourceId: 'local-skills',
            slug: 'code-review',
            name: 'Code Review',
            description: 'Deep review skill',
          ),
        ],
      );
      expect(slash.map((e) => e.name).toList(), <String>[
        'review',
        'code-review',
      ]);

      final at = buildAtSuggestions(
        query: 'chat',
        workspaceFiles: const <String>[
          'lib/ui/chat_screen.dart',
          'lib/main.dart',
        ],
        sessions: const <({HubRemoteSession session, String nodeName, bool isLocal})>[
          (
            session: HubRemoteSession(
              id: 'sess-chat',
              nodeId: 'node-1',
              title: 'Chat Parity',
              agentId: 'agy',
              status: 'idle',
            ),
            nodeName: 'Workstation',
            isLocal: false,
          ),
        ],
      );
      expect(at.map((e) => e.label).toList(), <String>[
        'lib/ui/chat_screen.dart',
        'Chat Parity',
      ]);
    });
  });

  group('Auto-Compact settings UI & local acpd compactionPolicy wiring', () {
    test(
      'propagates compactionPolicy into local session.create and session.update',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_autocompact_test_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': <String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'local-sess-1',
                    'nodeId': kLocalPhoneNodeId,
                    'title': 'AutoCompact Check',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': tmpDir.path,
                  },
                },
              });
            } else {
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': <String, Object?>{'ok': true},
              });
            }
          },
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'demo-acp',
                name: 'Demo ACP',
                installed: true,
                authStatus: 'signed_in',
              ),
            ],
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: p.join(tmpDir.path, 'workspaces'),
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await controller.init(autoConnect: false);
        addTearDown(controller.dispose);

        await controller.setAutoCompactPolicy(enabled: true);
        expect(controller.settings.autoCompactEnabled, isTrue);
        expect(controller.settings.autoCompactBudgetPercent, 80);

        await controller.createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: 'demo-acp',
          workspacePath: tmpDir.path,
          title: 'AutoCompact Check',
        );
        final createEnv = sent.firstWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(createEnv.payload['compactionPolicy'], <String, Object?>{
          'postTurnAutoCompact': true,
          'budgetPercent': 80,
          'forwardNativeEnv': true,
        });

        await controller.setAutoCompactPolicy(
          enabled: true,
          budgetTokens: 128000,
          clearBudgetPercent: true,
          forwardNativeEnv: false,
        );
        final updateEnvs = sent
            .where((e) => e.type == HubMessageType.sessionUpdate)
            .toList();
        expect(updateEnvs, isNotEmpty);
        expect(updateEnvs.last.payload['sessionId'], 'local-sess-1');
        expect(updateEnvs.last.payload['compactionPolicy'], <String, Object?>{
          'postTurnAutoCompact': true,
          'budgetTokens': 128000,
          'forwardNativeEnv': false,
        });
      },
    );

    testWidgets(
      'Settings sheet renders Auto-Compact card and updates presets',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await controller.init(autoConnect: false);
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => showPdaSettingsSheet(ctx, controller),
                  child: const Text('Open Settings'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Settings'));
        await tester.pumpAndSettle();

        final compactCard = find.byKey(
          const ValueKey<String>('settings-auto-compact-card'),
        );
        expect(compactCard, findsOneWidget);
        expect(
          find.descendant(of: compactCard, matching: find.text('Off')),
          findsOneWidget,
        );

        final compactSwitch = find.byKey(
          const ValueKey<String>('settings-auto-compact-switch'),
        );
        await tester.ensureVisible(compactSwitch);
        await tester.pumpAndSettle();
        await tester.tap(compactSwitch);
        await tester.pumpAndSettle();
        expect(controller.settings.autoCompactEnabled, isTrue);
        expect(controller.settings.autoCompactBudgetPercent, 80);
        expect(find.text('On · 80%'), findsOneWidget);

        final preset128k = find.byKey(
          const ValueKey<String>('auto-compact-tok-128k'),
        );
        await tester.ensureVisible(preset128k);
        await tester.pumpAndSettle();
        await tester.tap(preset128k);
        await tester.pumpAndSettle();
        expect(controller.settings.autoCompactBudgetTokens, 128000);
        expect(controller.settings.autoCompactBudgetPercent, isNull);
        expect(find.text('On · 128k'), findsOneWidget);
      },
    );
  });

  group('ChatScreen shell cues, / & @ popovers, and Fanout bypass parity', () {
    testWidgets(
      'renders ! and !! transcript badges, composer shell pill toggle/exit, and / & @ completion popovers',
      (tester) async {
        final workspaceDir = Directory.systemTemp.createTempSync(
          'pda_at_files_test_',
        );
        addTearDown(() {
          if (workspaceDir.existsSync()) {
            workspaceDir.deleteSync(recursive: true);
          }
        });
        File(
          p.join(workspaceDir.path, 'README.md'),
        ).writeAsStringSync('# Demo\n');
        final libDir = Directory(p.join(workspaceDir.path, 'lib'))
          ..createSync(recursive: true);
        File(p.join(libDir.path, 'main.dart')).writeAsStringSync(
          'void main() {}',
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await controller.init(autoConnect: false);
        addTearDown(controller.dispose);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-parity',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-parity',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Parity Session',
                'agentId': 'agy',
                'status': 'idle',
                'workspacePath': workspaceDir.path,
              },
              'availableCommands': <Object?>[
                <String, Object?>{
                  'name': 'review',
                  'description': 'Review pending git changes',
                  'inputHint': '[scope]',
                },
              ],
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'sh-shared',
                  'type': 'local_shell',
                  'command': 'pwd',
                  'stdout': '/tmp/demo',
                  'exitCode': 0,
                  'isRunning': false,
                  'sharedWithAgent': true,
                  'contextDelivered': true,
                  'timestamp': '2026-12-21T12:00:00Z',
                },
                <String, Object?>{
                  'id': 'sh-local',
                  'type': 'local_shell',
                  'command': 'env',
                  'stdout': 'SECRET=hidden',
                  'exitCode': 0,
                  'isRunning': false,
                  'sharedWithAgent': false,
                  'timestamp': '2026-12-21T12:00:01Z',
                },
              ],
            },
          ),
        );

        // Pre-warm local workspace file listing cache via real async I/O.
        final prewarmed = await tester.runAsync(
          () => controller.listWorkspaceFilesFor(
            kLocalPhoneNodeId,
            'sess-parity',
          ),
        );
        expect(prewarmed, contains('lib/main.dart'));

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-parity',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Transcript `!` (Shared) vs `!!` (Local only) shell cards.
        expect(find.text('! \$ pwd'), findsOneWidget);
        expect(find.text('Shared'), findsOneWidget);
        expect(find.text('!! \$ env'), findsOneWidget);
        expect(find.text('Local only'), findsOneWidget);

        // 2. Composer `!` / `!!` shell mode pill, toggle, and exit.
        final field = find.byType(TextField);
        await tester.enterText(field, '! git status');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-shell-mode-pill')),
          findsOneWidget,
        );
        expect(find.text('! Shell'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-shell-mode-pill')),
        );
        await tester.pumpAndSettle();
        expect(find.text('!! Local Shell'), findsOneWidget);
        expect(
          tester.widget<TextField>(field).controller?.text,
          '!! git status',
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-shell-mode-exit')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-shell-mode-pill')),
          findsNothing,
        );
        expect(tester.widget<TextField>(field).controller?.text, 'git status');

        // 3. Slash `/` completion popover with built-in `/compact` and ACP `/review`.
        await tester.enterText(field, '/rev');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-slash-popover')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('slash-item-review')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('slash-item-review')),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller?.text, '/review ');
        expect(
          find.byKey(const ValueKey<String>('composer-slash-popover')),
          findsNothing,
        );

        // 4. `@` completion popover listing workspace files.
        await tester.enterText(field, 'inspect @main');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-at-popover')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('at-item-lib/main.dart')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('at-item-lib/main.dart')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(field).controller?.text,
          'inspect @lib/main.dart ',
        );
      },
    );

    testWidgets(
      'BranchFanoutSheet inherits parent bypassPermissions by default and toggles to Read-only',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('pda_fanout_test_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (_) {},
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'agy',
                name: 'Antigravity',
                installed: true,
              ),
              HubRemoteAgent(
                id: 'codex',
                name: 'Codex',
                installed: true,
              ),
            ],
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: p.join(tmpDir.path, 'workspaces'),
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));
        addTearDown(controller.dispose);

        PdaFanoutSheetResult? result;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () async {
                    result = await showBranchFanoutSheet(
                      ctx,
                      controller: controller,
                      nodeId: kLocalPhoneNodeId,
                      currentAgentId: 'agy',
                      defaultBypassPermissions: true,
                    );
                  },
                  child: const Text('Open Fanout'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Fanout'));
        await tester.pumpAndSettle();

        // Both seeded targets inherit Bypass from the parent session.
        final chip0 = find.byKey(const ValueKey<String>('fanout-bypass-0'));
        final chip1 = find.byKey(const ValueKey<String>('fanout-bypass-1'));
        expect(chip0, findsOneWidget);
        expect(chip1, findsOneWidget);
        expect(find.text('⚡ Bypass'), findsNWidgets(2));
        expect(find.text('Read-only'), findsNothing);

        // Toggle target 1 to Read-only.
        await tester.tap(chip1);
        await tester.pumpAndSettle();
        expect(find.text('⚡ Bypass'), findsOneWidget);
        expect(find.text('Read-only'), findsOneWidget);

        // Arm the fanout and verify target specs.
        final armBtn = find.byKey(const ValueKey<String>('fanout-arm-button'));
        await tester.ensureVisible(armBtn);
        await tester.pumpAndSettle();
        await tester.tap(armBtn);
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.cleared, isFalse);
        expect(result!.config!.targets.length, 2);
        expect(result!.config!.targets[0].bypassPermissions, isTrue);
        expect(result!.config!.targets[1].bypassPermissions, isFalse);
      },
    );
  });
}
