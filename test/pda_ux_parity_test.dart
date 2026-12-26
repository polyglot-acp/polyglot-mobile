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

import 'support/async_test_helpers.dart';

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
    test('parses custom budgets, enforces strict per-model isolation, and round-trips', () {
      expect(
        ModelCompactionPolicy.parseCustomBudget('25%'),
        (tokens: null, percent: 25),
      );
      expect(
        ModelCompactionPolicy.parseCustomBudget('180k'),
        (tokens: 180000, percent: null),
      );
      expect(
        ModelCompactionPolicy.parseCustomBudget('0.5m'),
        (tokens: 500000, percent: null),
      );
      expect(
        ModelCompactionPolicy.parseCustomBudget('256,000'),
        (tokens: 256000, percent: null),
      );
      expect(ModelCompactionPolicy.parseCustomBudget('4%'), isNull);
      expect(ModelCompactionPolicy.parseCustomBudget('100%'), isNull);
      expect(ModelCompactionPolicy.parseCustomBudget('3k'), isNull);
      expect(ModelCompactionPolicy.parseCustomBudget('20m'), isNull);
      expect(ModelCompactionPolicy.parseCustomBudget(''), isNull);
      expect(ModelCompactionPolicy.parseCustomBudget('abc'), isNull);

      expect(
        const ModelCompactionPolicy(enabled: true, budgetPercent: 50)
            .formatBudgetLabel(),
        '50%',
      );
      expect(
        const ModelCompactionPolicy(enabled: true, budgetTokens: 200000)
            .formatBudgetLabel(),
        '200k',
      );
      expect(
        const ModelCompactionPolicy(enabled: true, budgetTokens: 1500000)
            .formatBudgetLabel(),
        '1.5m',
      );

      const base = PdaSettings();
      expect(base.autoCompactSummaryLabel, 'Native');
      expect(
        base.toCompactionPolicyJson(agentId: 'agy', modelId: 'gemini-3-pro'),
        <String, Object?>{
          'postTurnAutoCompact': false,
          'forwardNativeEnv': false,
        },
      );

      final withProPct = base.withModelCompactionPolicy(
        agentId: 'agy',
        modelId: 'gemini-3-pro',
        policy: const ModelCompactionPolicy(
          enabled: true,
          budgetPercent: 50,
          forwardNativeEnv: true,
        ),
      );
      expect(withProPct.autoCompactSummaryLabel, '1 custom');
      expect(
        withProPct.toCompactionPolicyJson(
          agentId: 'agy',
          modelId: 'gemini-3-pro',
        ),
        <String, Object?>{
          'postTurnAutoCompact': true,
          'budgetPercent': 50,
          'forwardNativeEnv': true,
        },
      );
      // Sibling model on the same provider must stay Native (no leakage).
      expect(
        withProPct.toCompactionPolicyJson(
          agentId: 'agy',
          modelId: 'gemini-3-flash',
        ),
        <String, Object?>{
          'postTurnAutoCompact': false,
          'forwardNativeEnv': false,
        },
      );
      expect(
        withProPct.toCompactionPolicyJson(agentId: 'agy'),
        <String, Object?>{
          'postTurnAutoCompact': false,
          'forwardNativeEnv': false,
        },
      );

      // Disabling preserves the saved budget while emitting Native wire JSON.
      final disabledButSaved = withProPct.withModelCompactionPolicy(
        agentId: 'agy',
        modelId: 'gemini-3-pro',
        policy: const ModelCompactionPolicy(
          enabled: false,
          budgetTokens: 180000,
          forwardNativeEnv: true,
        ),
      );
      expect(disabledButSaved.autoCompactSummaryLabel, 'Native');
      expect(
        disabledButSaved.modelCompactionPolicies['agy::gemini-3-pro'],
        const ModelCompactionPolicy(
          enabled: false,
          budgetTokens: 180000,
          forwardNativeEnv: true,
        ),
      );
      expect(
        disabledButSaved.toCompactionPolicyJson(
          agentId: 'agy',
          modelId: 'gemini-3-pro',
        ),
        <String, Object?>{
          'postTurnAutoCompact': false,
          'forwardNativeEnv': false,
        },
      );

      final roundTripped = PdaSettings.fromJson(disabledButSaved.toJson());
      expect(
        roundTripped.compactionPolicyFor(
          agentId: 'agy',
          modelId: 'gemini-3-pro',
        ),
        const ModelCompactionPolicy(
          enabled: false,
          budgetTokens: 180000,
          forwardNativeEnv: true,
        ),
      );

      final removed = roundTripped.withoutModelCompactionPolicy(
        'agy::gemini-3-pro',
      );
      expect(removed.modelCompactionPolicies, isEmpty);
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
      'propagates per-model compactionPolicy into session.create, session.config.set, and selective session.update',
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
        var createdCount = 0;

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              createdCount++;
              final sid = 'local-sess-$createdCount';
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
                    'id': sid,
                    'nodeId': kLocalPhoneNodeId,
                    'title': (env.payload['title'] as String?) ?? 'Session',
                    'agentId': (env.payload['agentId'] as String?) ?? 'demo-acp',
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
                configOptions: <HubRemoteConfigOption>[
                  HubRemoteConfigOption(
                    id: 'model',
                    name: 'Model',
                    category: 'model',
                    currentValue: 'model-1m',
                    options: <HubRemoteConfigChoice>[
                      HubRemoteConfigChoice(
                        value: 'model-1m',
                        name: 'Model 1M',
                      ),
                      HubRemoteConfigChoice(
                        value: 'model-200k',
                        name: 'Model 200K',
                      ),
                    ],
                  ),
                ],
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

        await controller.setModelCompactionPolicy(
          agentId: 'demo-acp',
          modelId: 'model-1m',
          policy: const ModelCompactionPolicy(
            enabled: true,
            budgetPercent: 50,
            forwardNativeEnv: true,
          ),
        );

        final sess1 = await controller.createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: 'demo-acp',
          modelId: 'model-1m',
          workspacePath: tmpDir.path,
          title: 'Model 1M Session',
        );
        final sess2 = await controller.createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: 'demo-acp',
          modelId: 'model-200k',
          workspacePath: tmpDir.path,
          title: 'Model 200K Session',
        );
        final createEnvs = sent
            .where((e) => e.type == HubMessageType.sessionCreate)
            .toList();
        expect(createEnvs, hasLength(2));
        expect(createEnvs[0].payload['compactionPolicy'], <String, Object?>{
          'postTurnAutoCompact': true,
          'budgetPercent': 50,
          'forwardNativeEnv': true,
        });
        expect(createEnvs[1].payload['compactionPolicy'], <String, Object?>{
          'postTurnAutoCompact': false,
          'forwardNativeEnv': false,
        });

        sent.clear();
        await controller.setModelCompactionPolicy(
          agentId: 'demo-acp',
          modelId: 'model-1m',
          policy: const ModelCompactionPolicy(
            enabled: true,
            budgetTokens: 180000,
            forwardNativeEnv: true,
          ),
        );
        await flushEventQueue();

        final selectiveUpdates = sent
            .where((e) => e.type == LocalHubMessageType.sessionUpdate)
            .toList();
        expect(selectiveUpdates, hasLength(1));
        expect(selectiveUpdates.single.payload['sessionId'], sess1.id);
        expect(
          selectiveUpdates.single.payload['compactionPolicy'],
          <String, Object?>{
            'postTurnAutoCompact': true,
            'budgetTokens': 180000,
            'forwardNativeEnv': true,
          },
        );

        // Switching session 2 onto model-1m immediately pushes model-1m's policy.
        sent.clear();
        await controller.setSessionConfig(
          nodeId: kLocalPhoneNodeId,
          sessionId: sess2.id,
          configId: 'model',
          value: 'model-1m',
        );
        final configSyncUpdates = sent
            .where((e) => e.type == LocalHubMessageType.sessionUpdate)
            .toList();
        expect(configSyncUpdates, hasLength(1));
        expect(configSyncUpdates.single.payload['sessionId'], sess2.id);
        expect(
          configSyncUpdates.single.payload['compactionPolicy'],
          <String, Object?>{
            'postTurnAutoCompact': true,
            'budgetTokens': 180000,
            'forwardNativeEnv': true,
          },
        );

        // Removing the model policy reverts both live sessions back to Native.
        sent.clear();
        await controller.removeModelCompactionPolicy('demo-acp::model-1m');
        await flushEventQueue();
        final revertUpdates = sent
            .where((e) => e.type == LocalHubMessageType.sessionUpdate)
            .toList();
        expect(revertUpdates, hasLength(2));
        for (final env in revertUpdates) {
          expect(env.payload['compactionPolicy'], <String, Object?>{
            'postTurnAutoCompact': false,
            'forwardNativeEnv': false,
          });
        }
      },
    );

    testWidgets(
      'Settings sheet manages per-model Auto-Compact policies with presets and custom budgets',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_autocompact_ui_test_',
        );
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
                authStatus: 'signed_in',
                configOptions: <HubRemoteConfigOption>[
                  HubRemoteConfigOption(
                    id: 'model',
                    name: 'Model',
                    category: 'model',
                    currentValue: 'gemini-3-pro',
                    options: <HubRemoteConfigChoice>[
                      HubRemoteConfigChoice(
                        value: 'gemini-3-pro',
                        name: 'Gemini 3 Pro',
                      ),
                      HubRemoteConfigChoice(
                        value: 'gemini-3-flash',
                        name: 'Gemini 3 Flash',
                      ),
                    ],
                  ),
                ],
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
        await tester.scrollUntilVisible(
          compactCard,
          250,
          scrollable: find.byType(Scrollable).last,
        );
        expect(compactCard, findsOneWidget);
        expect(
          find.descendant(of: compactCard, matching: find.text('Native')),
          findsOneWidget,
        );
        expect(
          find.text('Forward budget to provider native auto-compact env'),
          findsNothing,
        );

        // Add Gemini 3 Pro via the + Add model menu.
        final addBtn = find.byKey(
          const ValueKey<String>('settings-add-compaction-model-btn'),
        );
        await tester.ensureVisible(addBtn);
        await tester.pumpAndSettle();
        await tester.tap(addBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Antigravity · Gemini 3 Pro'));
        await tester.pumpAndSettle();

        expect(
          controller.settings.compactionPolicyFor(
            agentId: 'agy',
            modelId: 'gemini-3-pro',
          ),
          const ModelCompactionPolicy(
            enabled: true,
            budgetPercent: 50,
            forwardNativeEnv: true,
          ),
        );
        expect(
          controller.settings.compactionPolicyFor(
            agentId: 'agy',
            modelId: 'gemini-3-flash',
          ),
          ModelCompactionPolicy.nativeDefault,
        );
        expect(
          find.descendant(of: compactCard, matching: find.text('1 custom')),
          findsOneWidget,
        );

        // Switch preset to 200k.
        final preset200k = find.byKey(
          const ValueKey<String>('auto-compact-agy::gemini-3-pro-tok-200k'),
        );
        await tester.ensureVisible(preset200k);
        await tester.pumpAndSettle();
        await tester.tap(preset200k);
        await tester.pumpAndSettle();
        expect(
          controller.settings
              .compactionPolicyFor(agentId: 'agy', modelId: 'gemini-3-pro')
              .budgetTokens,
          200000,
        );

        // Open custom budget editor, validate error handling, then apply 180k.
        final customChip = find.byKey(
          const ValueKey<String>('auto-compact-agy::gemini-3-pro-custom'),
        );
        await tester.ensureVisible(customChip);
        await tester.pumpAndSettle();
        await tester.tap(customChip);
        await tester.pumpAndSettle();

        final customInput = find.byKey(
          const ValueKey<String>('auto-compact-agy::gemini-3-pro-custom-input'),
        );
        final applyBtn = find.byKey(
          const ValueKey<String>('auto-compact-agy::gemini-3-pro-custom-apply'),
        );
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.enterText(customInput, '2%');
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>(
              'auto-compact-agy::gemini-3-pro-custom-error',
            ),
          ),
          findsOneWidget,
        );

        await tester.enterText(customInput, '180k');
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();
        expect(
          controller.settings.compactionPolicyFor(
            agentId: 'agy',
            modelId: 'gemini-3-pro',
          ),
          const ModelCompactionPolicy(
            enabled: true,
            budgetTokens: 180000,
            forwardNativeEnv: true,
          ),
        );
        expect(find.text('Custom · 180k'), findsOneWidget);

        // Toggle off preserves 180k while reverting to Native; toggle on restores it.
        final rowSwitch = find.byKey(
          const ValueKey<String>('compaction-policy-switch-agy::gemini-3-pro'),
        );
        await tester.ensureVisible(rowSwitch);
        await tester.pumpAndSettle();
        await tester.tap(rowSwitch);
        await tester.pumpAndSettle();
        expect(
          controller.settings.compactionPolicyFor(
            agentId: 'agy',
            modelId: 'gemini-3-pro',
          ),
          const ModelCompactionPolicy(
            enabled: false,
            budgetTokens: 180000,
            forwardNativeEnv: true,
          ),
        );
        expect(controller.settings.autoCompactSummaryLabel, 'Native');

        await tester.tap(rowSwitch);
        await tester.pumpAndSettle();
        expect(
          controller.settings.compactionPolicyFor(
            agentId: 'agy',
            modelId: 'gemini-3-pro',
          ),
          const ModelCompactionPolicy(
            enabled: true,
            budgetTokens: 180000,
            forwardNativeEnv: true,
          ),
        );

        // Remove policy cleanly.
        final removeBtn = find.byKey(
          const ValueKey<String>('compaction-policy-remove-agy::gemini-3-pro'),
        );
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();
        expect(controller.settings.modelCompactionPolicies, isEmpty);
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
