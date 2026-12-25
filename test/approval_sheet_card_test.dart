import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/approval_sheet_card.dart';
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_audio_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

Widget _wrapCard(
  Widget child, {
  Brightness brightness = Brightness.dark,
  EdgeInsets viewInsets = EdgeInsets.zero,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
}) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
    builder: (context, appChild) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: kNarrowPhoneViewport,
        padding: padding,
        viewPadding: padding,
        viewInsets: viewInsets,
      ),
      child: appChild!,
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: child,
        ),
      ),
    ),
  ),
);

HubRemoteApprovalRequest _multiQuestionRequest({String id = 'elicit-1'}) =>
    HubRemoteApprovalRequest(
      approvalId: id,
      nodeId: 'node-remote',
      sessionId: 'sess-td010',
      kind: 'question',
      receivedAt: DateTime.utc(2026, 12, 26, 4, 0),
      question: const <String, Object?>{
        'mode': 'form',
        'message': 'The agent has 4 questions.',
        'elicitationId': 'elicit-1',
        'requestedSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'target': <String, Object?>{
              'type': 'string',
              'title': 'Which target environment?',
              'description': 'Deploy',
              'oneOf': <Map<String, Object?>>[
                <String, Object?>{
                  'const': 'staging',
                  'title': '(Recommended) Staging cluster',
                  'description': 'Safe isolated verification',
                },
                <String, Object?>{
                  'const': 'prod',
                  'title': 'Production cluster',
                },
              ],
            },
            'checks': <String, Object?>{
              'type': 'array',
              'title': 'Which checks should run?',
              'items': <String, Object?>{
                'type': 'string',
                'oneOf': <Map<String, Object?>>[
                  <String, Object?>{'const': 'lint', 'title': 'Static lint'},
                  <String, Object?>{'const': 'unit', 'title': 'Unit tests'},
                  <String, Object?>{'const': 'apk', 'title': 'Debug APK'},
                ],
              },
            },
            'branch': <String, Object?>{
              'type': 'string',
              'title': 'Branch strategy?',
              'enum': <String>['main', 'None of the above'],
            },
            'branch_note': <String, Object?>{
              'type': 'string',
              'title': 'Custom branch note',
            },
            'notify': <String, Object?>{
              'type': 'boolean',
              'title': 'Notify on finish?',
            },
          },
        },
      },
    );

HubRemoteApprovalRequest _permissionRequest({String id = 'perm-1'}) =>
    HubRemoteApprovalRequest(
      approvalId: id,
      nodeId: 'node-remote',
      sessionId: 'sess-td010',
      kind: 'permission',
      receivedAt: DateTime.utc(2026, 12, 26, 4, 0),
      permission: const HubRemotePendingPermission(
        toolCallId: 'tc-1',
        toolName: 'run_command',
        title: 'Run shell command',
        commandPreview: 'flutter test test/approval_sheet_card_test.dart',
        options: <HubRemotePermissionOption>[
          HubRemotePermissionOption(
            optionId: 'opt_once',
            name: 'Allow Once',
            kind: 'allow_once',
          ),
          HubRemotePermissionOption(
            optionId: 'opt_always',
            name: 'Allow Always',
            kind: 'allow_always',
          ),
          HubRemotePermissionOption(
            optionId: 'opt_deny',
            name: 'Deny',
            kind: 'reject_once',
          ),
        ],
      ),
    );

void main() {
  group('TD-010 ApprovalSheetCard (Structured ask_question & Fast Island)', () {
    testWidgets(
      'canonical multi-question ask_question renders choices, steps through, '
      'submits exact ACP elicitation content, and resets on approvalId change',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final outcomes = <HubApprovalOutcome>[];

        await tester.pumpWidget(
          _wrapCard(
            ApprovalSheetCard(
              request: _multiQuestionRequest(),
              onDecide: outcomes.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Step 1: Single-select renders structured choices + Recommended badge
        // (never the broken bare "The agent has 4 questions." TextField).
        expect(find.text('1 / 4'), findsOneWidget);
        expect(find.text('Which target environment?'), findsOneWidget);
        expect(find.text('Staging cluster'), findsOneWidget);
        expect(find.text('Recommended'), findsOneWidget);
        expect(find.text('The agent has 4 questions.'), findsNothing);

        await tester.tap(find.text('Staging cluster'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('approval-question-primary')));
        await tester.pumpAndSettle();

        // Step 2: Multi-select array allows picking multiple options.
        expect(find.text('2 / 4'), findsOneWidget);
        expect(find.text('Which checks should run?'), findsOneWidget);
        await tester.tap(find.text('Static lint'));
        await tester.tap(find.text('Unit tests'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('approval-question-primary')));
        await tester.pumpAndSettle();

        // Step 3: Companion `_note` folds "None of the above" into "Other…".
        expect(find.text('3 / 4'), findsOneWidget);
        expect(find.text('None of the above'), findsNothing);
        await tester.tap(find.text('Other…'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('approval-question-input-branch')),
          'feat/td-010',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('approval-question-primary')));
        await tester.pumpAndSettle();

        // Step 4: Boolean Yes/No and Submit emits canonical content map.
        expect(find.text('4 / 4'), findsOneWidget);
        await tester.tap(find.text('Yes'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('approval-question-primary')));
        await tester.pumpAndSettle();

        expect(outcomes, hasLength(1));
        expect(outcomes.single.kind, 'elicitation_accept');
        expect(outcomes.single.content, <String, Object?>{
          'target': 'staging',
          'checks': <String>['lint', 'unit'],
          'branch': 'None of the above',
          'branch_note': 'feat/td-010',
          'notify': true,
        });

        // Decline & Cancel also emit canonical outcomes, and new approvalId resets step.
        await tester.tap(find.text('Decline'));
        await tester.tap(find.text('Cancel'));
        expect(outcomes[1].kind, 'elicitation_decline');
        expect(outcomes[2].kind, 'elicitation_cancel');

        await tester.pumpWidget(
          _wrapCard(
            ApprovalSheetCard(
              request: _multiQuestionRequest(id: 'elicit-2'),
              onDecide: outcomes.add,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 / 4'), findsOneWidget);
      },
    );

    testWidgets(
      'permission Altitude-2 island elevates Allow Always tap vs flick-to-Enable-Bypass '
      'and keeps Allow Once / Deny secondary',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final decided = <HubApprovalOutcome>[];
        final escalated = <HubApprovalOutcome>[];

        await tester.pumpWidget(
          _wrapCard(
            ApprovalSheetCard(
              request: _permissionRequest(),
              pendingCount: 2,
              onDecide: decided.add,
              onEnableBypassAndDecide: escalated.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final heroFinder = find.byKey(
          const ValueKey<String>('approval-allow-always-hero'),
        );
        expect(heroFinder, findsOneWidget);
        expect(find.text('Allow Always'), findsOneWidget);
        expect(find.text('· flick → Enable Bypass'), findsOneWidget);
        expect(find.text('+1 more'), findsOneWidget);

        // 1. Single tap -> Allow Always (no bypass escalation).
        await tester.tap(heroFinder);
        await tester.pumpAndSettle();
        expect(decided, hasLength(1));
        expect(decided.single.kind, 'permission_selected');
        expect(decided.single.optionId, 'opt_always');
        expect(escalated, isEmpty);

        // 2. Sub-threshold horizontal drag (> 18px touch slop, < 44px threshold)
        // snaps back without triggering either callback.
        await tester.drag(heroFinder, const Offset(28, 0));
        await tester.pumpAndSettle();
        expect(decided, hasLength(1));
        expect(escalated, isEmpty);

        // 3. Mid-drag approvalId change invalidates active flick (anti-TOCTOU).
        final gesture = await tester.startGesture(tester.getCenter(heroFinder));
        await gesture.moveBy(const Offset(60, 0));
        await tester.pump();
        await tester.pumpWidget(
          _wrapCard(
            ApprovalSheetCard(
              request: _permissionRequest(id: 'perm-2'),
              pendingCount: 1,
              onDecide: decided.add,
              onEnableBypassAndDecide: escalated.add,
            ),
          ),
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(decided, hasLength(1));
        expect(escalated, isEmpty);

        // 4. Light horizontal flick -> Enable Bypass + approve.
        await tester.fling(heroFinder, const Offset(72, 0), 600);
        await tester.pumpAndSettle();
        expect(escalated, hasLength(1));
        expect(escalated.single.kind, 'permission_selected');
        expect(escalated.single.optionId, 'opt_always');

        // 5. Secondary Allow Once, Deny, and Cancel actions remain lower-weight & functional.
        await tester.tap(
          find.byKey(const ValueKey<String>('approval-secondary-opt_once')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('approval-secondary-opt_deny')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('approval-permission-cancel')),
        );
        await tester.pumpAndSettle();
        expect(decided.map((o) => o.optionId ?? o.kind).toList(), <String>[
          'opt_always',
          'opt_once',
          'opt_deny',
          'permission_cancelled',
        ]);

        // 5. When bypass is already active (callback omitted), flick hint is hidden.
        await tester.pumpWidget(
          _wrapCard(
            ApprovalSheetCard(
              request: _permissionRequest(),
              onDecide: decided.add,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('· flick → Enable Bypass'), findsNothing);
      },
    );

    testWidgets(
      '360x792 dark & light layout gate with IME open and zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);

        for (final brightness in <Brightness>[
          Brightness.dark,
          Brightness.light,
        ]) {
          for (final viewInsets in <EdgeInsets>[
            EdgeInsets.zero,
            const EdgeInsets.only(bottom: 300),
          ]) {
            await tester.pumpWidget(
              _wrapCard(
                ApprovalSheetCard(
                  request: _multiQuestionRequest(),
                  onDecide: (_) {},
                ),
                brightness: brightness,
                viewInsets: viewInsets,
              ),
            );
            // pumpAndSettle verifies zero idle tickers in addition to layout.
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final visibleBottom =
                kNarrowPhoneViewport.height - viewInsets.bottom;
            final qRect = tester.getRect(find.byType(ApprovalSheetCard));
            expect(qRect.left, greaterThanOrEqualTo(0));
            expect(qRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
            expect(qRect.bottom, lessThanOrEqualTo(visibleBottom));

            await tester.pumpWidget(
              _wrapCard(
                ApprovalSheetCard(
                  request: _permissionRequest(),
                  onDecide: (_) {},
                  onEnableBypassAndDecide: (_) {},
                ),
                brightness: brightness,
                viewInsets: viewInsets,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final pRect = tester.getRect(find.byType(ApprovalSheetCard));
            expect(pRect.left, greaterThanOrEqualTo(0));
            expect(pRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
            expect(pRect.bottom, lessThanOrEqualTo(visibleBottom));
          }
        }
      },
    );

    testWidgets(
      'ChatScreen wires flick-to-Enable-Bypass to approval.decide + session.config.set',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final dir = Directory.systemTemp.createTempSync('polyglot_td010_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final harness = FakeLocalEngineHarness(supportDir: dir);
        addTearDown(harness.dispose);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              uiMode: PdaSettings.uiModeStudio,
            ),
          ),
          localAcpdService: harness.service,
          voiceAudioBridge: bridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        const sid = 'sess-td010-bypass';
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            status: 'needs_permission',
            extraPayload: <String, Object?>{
              'pendingApprovals': <Map<String, Object?>>[
                _permissionRequest(id: 'perm-chat-1')
                    .toJson()
                    ..['nodeId'] = kLocalPhoneNodeId
                    ..['sessionId'] = sid,
              ],
            },
          ),
        );

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'supernova',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'supernova',
              ),
              home: ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: sid,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        final heroFinder = find.byKey(
          const ValueKey<String>('approval-allow-always-hero'),
        );
        expect(heroFinder, findsOneWidget);
        await tester.fling(heroFinder, const Offset(72, 0), 600);
        await tester.pump(const Duration(milliseconds: 250));

        final decideEnv = harness.sent
            .where((e) => e.type == HubMessageType.approvalDecide)
            .single;
        expect(decideEnv.payload['approvalId'], 'perm-chat-1');
        final outcome = decideEnv.payload['outcome']! as Map<String, Object?>;
        expect(outcome['kind'], 'permission_selected');
        expect(outcome['optionId'], 'opt_always');

        final configEnv = harness.sent
            .where((e) => e.type == HubMessageType.sessionConfigSet)
            .single;
        expect(configEnv.payload['configId'], 'mode');
        expect(configEnv.payload['value'], 'bypass-permissions');

        // R1 regression: inside ChatScreen (Studio mode) with 300dp IME open
        // and tall structured question + Other input expanded, ApprovalSheetCard
        // stays strictly below ChatFloatingHeader and above the keyboard.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 3,
            status: 'needs_permission',
            extraPayload: <String, Object?>{
              'pendingApprovals': <Map<String, Object?>>[
                _multiQuestionRequest(id: 'elicit-ime-1')
                    .toJson()
                    ..['nodeId'] = kLocalPhoneNodeId
                    ..['sessionId'] = sid,
              ],
            },
          ),
        );
        const imeInsets = EdgeInsets.only(bottom: 300);
        const safePadding = EdgeInsets.only(top: 44, bottom: 24);
        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'supernova',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'supernova',
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  size: kNarrowPhoneViewport,
                  padding: safePadding,
                  viewPadding: safePadding,
                  viewInsets: imeInsets,
                ),
                child: child!,
              ),
              home: ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: sid,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.ensureVisible(find.text('Other…'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Other…'));
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('approval-question-input-target')),
          findsOneWidget,
        );

        final headerRect = tester.getRect(find.byType(ChatFloatingHeader));
        final cardRect = tester.getRect(find.byType(ApprovalSheetCard));
        expect(cardRect.top, greaterThanOrEqualTo(headerRect.bottom));
        expect(
          cardRect.bottom,
          lessThanOrEqualTo(kNarrowPhoneViewport.height - imeInsets.bottom),
        );
      },
    );
  });
}
