import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/hooks/mobile_capability_bootstrap_hook.dart';
import 'package:polyglot_mobile/state/hooks/mobile_session_hook_pipeline.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'package:polyglot_mobile/state/rich_inline_capabilities.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_local_engine.dart';
import 'support/fake_mcp_delegate.dart';
import 'support/wire_fixtures.dart';

HostHookInvokePayload _beforePromptInvoke({
  required String sessionId,
  required String invocationId,
  String? prompt,
  List<ContentBlock> blocks = const <ContentBlock>[],
  HookBranchScope branchScope = HookBranchScope.mainline,
  String? branchId,
}) => HostHookInvokePayload(
  invocationId: invocationId,
  event: ProtocolHookEvent.beforePrompt,
  sessionId: sessionId,
  agentId: 'demo-acp',
  branchScope: branchScope,
  branchId: branchId,
  timeoutMs: 2000,
  failurePolicy: HookFailurePolicy.failOpen,
  prompt: prompt,
  blocks: blocks,
);

final class _DirectHttpOverrides extends HttpOverrides {}

Future<Map<String, Object?>> _postRpc(
  Uri uri, {
  required String token,
  required Map<String, Object?> body,
}) => HttpOverrides.runZoned(() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    expect(resp.statusCode, 200, reason: raw);
    return (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}, createHttpClient: _DirectHttpOverrides().createHttpClient);

void main() {
  group('ADR 0008 MobileCapabilityBootstrapHook lifecycle backbone', () {
    test(
      'canonical lifecycle: start -> side-branch ignore -> turn 1 blocks-only inject '
      '-> turn 2+ passthrough -> attachment preservation -> compaction/handoff re-arm dedupe '
      '-> hydrate & sessionEnd cleanup -> compact vendor-neutral envelope',
      () async {
        var includePhoneUse = false;
        final hasHistory = <String, bool>{
          'sess_hydrated': true,
          'sess_empty': false,
        };
        final hook = MobileCapabilityBootstrapHook(
          mountedMcpServerNamesProvider: () => <String>[
            'polyglot_app',
            'polyglot_plan',
            if (includePhoneUse) 'polyglot_phone_use',
          ],
          hasExistingTranscriptProvider: (sid) => hasHistory[sid] ?? false,
        );
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[hook],
        );

        // 1. SessionStart arms mainline; side-branch prompts never disarm it.
        await pipeline.runSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess_1',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
            supportsSystemPrompt: false,
          ),
        );
        expect(hook.isArmed('sess_1'), isTrue);

        final sideRes = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(
            sessionId: 'sess_1',
            invocationId: 'inv_side',
            prompt: 'Side branch ask',
            branchScope: HookBranchScope.sideBranch,
            branchId: 'br_1',
          ),
        );
        expect(sideRes.action, HookAction.continueAction);
        expect(sideRes.blocks, isNull);
        expect(hook.isArmed('sess_1'), isTrue);

        // 2. Turn 1 injects compact vendor-neutral envelope via blocks ONLY (prompt null).
        final turn1 = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(
            sessionId: 'sess_1',
            invocationId: 'inv_1',
            prompt: 'Fix the failing test',
          ),
        );
        expect(turn1.action, HookAction.continueAction);
        expect(turn1.prompt, isNull);
        expect(turn1.toJson().containsKey('prompt'), isFalse);
        final injectedText = (turn1.blocks!.single as TextContent).text;
        expect(injectedText, startsWith('<polyglot_session_context>\n'));
        expect(injectedText, contains('Client: Polyglot Mobile.'));
        expect(injectedText, contains('polyglot_app, polyglot_plan'));
        expect(injectedText, contains(RichInlineCapabilities.compactSummary));
        expect(
          injectedText,
          endsWith('</polyglot_session_context>\n\nFix the failing test'),
        );
        expect(injectedText.length, lessThan(700));
        expect(injectedText.toLowerCase(), isNot(contains('claude')));
        expect(injectedText.toLowerCase(), isNot(contains('gemini')));
        expect(hook.isArmed('sess_1'), isFalse);

        // 3. Turn 2+ passes straight through (KV-cache friendly).
        final turn2 = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(
            sessionId: 'sess_1',
            invocationId: 'inv_2',
            prompt: 'Follow-up turn',
          ),
        );
        expect(turn2.prompt, isNull);
        expect(turn2.blocks, isNull);
        expect(turn2.toJson().containsKey('blocks'), isFalse);

        // 4. Completed compaction re-arms ONCE per entryId and preserves attachments.
        includePhoneUse = true;
        pipeline.notifyCompactionCompleted(
          'sess_1',
          compactionEntryId: 'cmp_1',
        );
        expect(hook.isArmed('sess_1'), isTrue);

        const img = ImageContent(data: 'AAAA', mimeType: 'image/png');
        final postCompact = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(
            sessionId: 'sess_1',
            invocationId: 'inv_3',
            prompt: 'Describe screenshot',
            blocks: const <ContentBlock>[
              img,
              TextContent('Describe screenshot'),
            ],
          ),
        );
        expect(postCompact.blocks, hasLength(2));
        expect(postCompact.blocks!.first, isA<ImageContent>());
        expect(
          (postCompact.blocks![1] as TextContent).text,
          contains('polyglot_phone_use'),
        );
        expect(hook.isArmed('sess_1'), isFalse);

        // Duplicate completed compaction entryId is ignored.
        pipeline.notifyCompactionCompleted(
          'sess_1',
          compactionEntryId: 'cmp_1',
        );
        expect(hook.isArmed('sess_1'), isFalse);

        // Provider switch re-arms once; image-only turn prepends text block cleanly.
        pipeline.notifyProviderSwitched('sess_1', handoffEntryId: 'ho_1');
        expect(hook.isArmed('sess_1'), isTrue);
        final imageOnly = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(
            sessionId: 'sess_1',
            invocationId: 'inv_img_only',
            prompt: '',
            blocks: const <ContentBlock>[img],
          ),
        );
        expect(imageOnly.blocks, hasLength(2));
        expect(imageOnly.blocks!.first, isA<TextContent>());
        expect(imageOnly.blocks![1], isA<ImageContent>());
        expect(hook.isArmed('sess_1'), isFalse);

        // 5. Hydrate: non-empty transcript disarms & respects seeded IDs; empty arms.
        pipeline.seedSeenCompactions('sess_hydrated', const <String>[
          'cmp_old',
        ]);
        await pipeline.runSessionHydrate(
          const SessionLifecycleContext(
            sessionId: 'sess_hydrated',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_hydrated'), isFalse);
        pipeline.notifyCompactionCompleted(
          'sess_hydrated',
          compactionEntryId: 'cmp_old',
        );
        expect(hook.isArmed('sess_hydrated'), isFalse);

        await pipeline.runSessionHydrate(
          const SessionLifecycleContext(
            sessionId: 'sess_empty',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_empty'), isTrue);

        // 6. SessionEnd cleans up armed state.
        await pipeline.runSessionEnd(
          const SessionEndHookContext(
            sessionId: 'sess_empty',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_empty'), isFalse);
      },
    );
  });

  group('LocalAcpdService ADR 0008 wire integration backbone', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('polyglot_hook_wire_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'cleans up on failed create, attaches hookSubscriptions + systemPrompt/envOverrides, '
      'handles omitted-blocks plain-text wire shape, keeps visible transcript clean, '
      're-arms on compaction, and attaches hookSubscriptions on hydrate',
      () async {
        var failNextCreate = true;
        final endedSessions = <String>[];
        final endedSignal = TestSignal();
        final sentSignal = TestSignal();
        addTearDown(() {
          endedSignal.dispose();
          sentSignal.dispose();
        });
        final bootstrapHook = MobileCapabilityBootstrapHook(
          mountedMcpServerNamesProvider: () => const <String>[
            'polyglot_app',
            'polyglot_plan',
          ],
        );
        final customRunner = _CustomLifecycleTestRunner(
          onEnd: (sid) {
            endedSessions.add(sid);
            endedSignal.emit();
          },
          startResult: const SessionLifecycleHookResult(
            systemPromptBlocks: <String>['Extra host note'],
            envOverrides: <String, String>{'POLYGLOT_HOOK_TEST': '1'},
          ),
        );
        final sessionStore = LocalSessionStore(
          sessionsDir: p.join(tempDir.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        sessionStore.recordCreatedSession(
          HubRemoteSession(
            id: 'sess_persisted',
            nodeId: kLocalPhoneNodeId,
            title: 'Persisted Session',
            agentId: 'demo-acp',
            status: 'idle',
            workspacePath: p.join(tempDir.path, 'workspaces'),
          ),
        );
        sessionStore.ingestEnvelope(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_persisted',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u_old', text: 'Earlier question'),
              wireAssistantEntry(id: 'a_old', text: 'Earlier reply'),
              wireCompactionEntry(id: 'cmp_old', status: 'completed'),
            ],
          ),
        );
        await sessionStore.flush();
        sessionStore.dispose();

        late FakeLocalEngineHarness harness;
        harness = FakeLocalEngineHarness(
          supportDir: tempDir,
          hookPipeline: MobileSessionHookPipeline(
            runners: <LifecycleHookRunner>[bootstrapHook, customRunner],
          ),
          customHandler: (env) {
            sentSignal.emit();
            if (env.type == HubMessageType.sessionCreate) {
              if (failNextCreate) {
                failNextCreate = false;
                harness.emitError(
                  env.id,
                  code: 'create_failed',
                  message: 'boom',
                );
                return;
              }
              final sid = env.payload['sessionId'] as String;
              harness.emit(<String, Object?>{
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
                    'title': 'Hook Wire Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': p.join(tempDir.path, 'workspaces'),
                  },
                },
              });
            } else {
              harness.emitAck(env.id, detail: 'ok');
            }
          },
        );
        addTearDown(harness.dispose);
        addTearDown(harness.service.flushPersistedSessions);
        await harness.service.init();

        // 1. Failed createSession runs SessionEnd cleanup.
        await expectLater(
          harness.service.createSession(agentId: 'demo-acp'),
          throwsA(isA<HubRelayException>()),
        );
        await waitForListenable(
          endedSignal,
          () => endedSessions.length == 1,
          reason: 'SessionEnd cleanup did not run after failed createSession',
        );
        expect(endedSessions, hasLength(1));
        expect(bootstrapHook.isArmed(endedSessions.first), isFalse);

        // 2. Successful create attaches hookSubscriptions + systemPrompt + envOverrides.
        final created = await harness.service.createSession(
          agentId: 'demo-acp',
        );
        final createEnv = harness.sent
            .where((e) => e.type == HubMessageType.sessionCreate)
            .last;
        final subs = createEnv.payload['hookSubscriptions'] as List<Object?>?;
        expect(subs, hasLength(1));
        expect(
          (subs!.first! as Map<Object?, Object?>)['event'],
          'before_prompt',
        );
        final sp = createEnv.payload['systemPrompt'] as Map<Object?, Object?>?;
        expect(sp?['mode'], 'append');
        expect(sp?['text'], contains('Extra host note'));
        expect(
          (createEnv.payload['envOverrides'] as Map<Object?, Object?>?)?[
              'POLYGLOT_HOOK_TEST'],
          '1',
        );

        // 3. Primary acpd-core wire shape: `blocks` omitted on plain-text prompt.
        harness.emit(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_plain',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_plain_1',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'List my projects',
          },
        });
        await waitForListenable(
          sentSignal,
          () => harness.sent.any((e) => e.type == HubMessageType.hostHookResult),
          reason: 'hostHookResult was not sent for plain-text prompt invoke',
        );

        final results = harness.sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .toList();
        expect(results, hasLength(1));
        expect(results.single.correlationId, 'evt_hook_plain');
        expect(results.single.payload.containsKey('prompt'), isFalse);
        final firstBlockText =
            ((results.single.payload['blocks'] as List<Object?>).first!
                as Map<Object?, Object?>)['text']
                as String;
        expect(firstBlockText, contains('<polyglot_session_context>'));
        expect(firstBlockText, endsWith('List my projects'));

        // 4. Visible transcript mirror stays clean.
        final mirrors = PdaSessionMirrorStore(
          findKnownSessionHeader: (_, _) => created,
          onRequestResync: (_, _, _) {},
        );
        mirrors.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: created.id,
            seq: 1,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireUserEntry(id: 'u_1', text: 'List my projects'),
              },
            ],
          ),
        );
        expect(
          mirrors.mirrorFor(kLocalPhoneNodeId, created.id)!.entries.single.text,
          'List my projects',
        );

        // 5. Completed mainline compaction delta re-arms once for next turn.
        harness.emitDelta(
          sessionId: created.id,
          seq: 2,
          ops: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': wireCompactionEntry(
                id: 'cmp_wire_1',
                status: 'completed',
              ),
            },
          ],
        );
        await flushEventQueue();
        expect(bootstrapHook.isArmed(created.id), isTrue);
        harness.emit(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_post_cmp',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_post_cmp',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'After compaction',
          },
        });
        await waitForListenable(
          sentSignal,
          () =>
              harness.sent
                  .where((e) => e.type == HubMessageType.hostHookResult)
                  .length >=
              2,
          reason: 'second hostHookResult after compaction was not sent',
        );
        expect(
          harness.sent
              .where((e) => e.type == HubMessageType.hostHookResult)
              .length,
          2,
        );

        // 6. Persisted session is indexed lazily on init() and attaches
        // hookSubscriptions upon on-demand hydration.
        expect(
          harness.sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          isEmpty,
        );
        await harness.service.ensureSessionHydrated('sess_persisted');
        final hydrateEnv = harness.sent
            .where((e) => e.type == LocalHubMessageType.sessionHydrate)
            .single;
        expect(hydrateEnv.payload['sessionId'], 'sess_persisted');
        expect(
          (hydrateEnv.payload['hookSubscriptions'] as List<Object?>?),
          hasLength(1),
        );
      },
    );
  });

  group('Pipeline policy, MCP initialize.instructions & RichInlineCapabilities SoT', () {
    testWidgets(
      'MobileSessionHookPipeline enforces fail_closed timeout, permission deny, and multi-runner chaining',
      (tester) async {
        final stalledHook = Completer<HostHookResultPayload?>();
        addTearDown(() {
          if (!stalledHook.isCompleted) stalledHook.complete(null);
        });
        final slowFailClosed = _CustomProtocolTestRunner(
          runnerId: 'slow-fail-closed',
          subs: const <HookSubscription>[
            HookSubscription(
              event: ProtocolHookEvent.beforePrompt,
              failurePolicy: HookFailurePolicy.failClosed,
            ),
            HookSubscription(
              event: ProtocolHookEvent.onPermissionRequest,
              failurePolicy: HookFailurePolicy.failClosed,
            ),
          ],
          handler: (invoke) async {
            if (invoke.event == ProtocolHookEvent.beforePrompt) {
              return stalledHook.future;
            }
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.deny,
              reason: 'blocked by policy',
            );
          },
        );
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[slowFailClosed],
        );
        final timedOutFuture = pipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv_to',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'sess_p',
            agentId: 'demo-acp',
            timeoutMs: 50,
            failurePolicy: HookFailurePolicy.failClosed,
            prompt: 'hello',
          ),
        );
        await tester.pump(const Duration(milliseconds: 55));
        final timedOut = await timedOutFuture;
        expect(timedOut.action, HookAction.reject);
        expect(timedOut.error, contains('timed out'));

        final denied = await pipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv_perm',
            event: ProtocolHookEvent.onPermissionRequest,
            sessionId: 'sess_p',
            agentId: 'demo-acp',
            timeoutMs: 200,
            failurePolicy: HookFailurePolicy.failClosed,
          ),
        );
        expect(denied.action, HookAction.deny);
        expect(denied.reason, 'blocked by policy');

        final chainA = _CustomProtocolTestRunner(
          runnerId: 'chain-a',
          subs: const <HookSubscription>[
            HookSubscription(event: ProtocolHookEvent.beforePrompt),
          ],
          handler: (invoke) async => HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.continueAction,
            blocks: <ContentBlock>[TextContent('A:${invoke.prompt ?? ''}')],
          ),
        );
        final chainB = _CustomProtocolTestRunner(
          runnerId: 'chain-b',
          subs: const <HookSubscription>[
            HookSubscription(event: ProtocolHookEvent.beforePrompt),
          ],
          handler: (invoke) async => HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.continueAction,
            blocks: <ContentBlock>[
              TextContent('${(invoke.blocks.first as TextContent).text}|B'),
            ],
          ),
        );
        final chained = await MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[chainA, chainB],
        ).evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv_chain',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'sess_c',
            agentId: 'demo-acp',
            timeoutMs: 2000,
            prompt: 'hi',
          ),
        );
        expect(chained.action, HookAction.continueAction);
        expect((chained.blocks!.first as TextContent).text, 'A:hi|B');
      },
    );

    test(
      'PdaMcpServer initialize.instructions exposes mounted servers & RichInlineCapabilities bounds match',
      () async {
        final phoneUse = PhoneUseService()..setEnabled(true);
        final server = PdaMcpServer(
          delegate: FakeMcpDelegate(),
          phoneUseService: phoneUse,
        );
        await server.ensureStarted();
        try {
          final resp = await _postRpc(
            Uri.parse('http://127.0.0.1:${server.port}/mcp'),
            token: server.authTokenForTesting!,
            body: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
              'params': <String, Object?>{'protocolVersion': '2025-06-18'},
            },
          );
          final instructions =
              ((resp['result']! as Map<Object?, Object?>)['instructions']
                  as String?) ??
              '';
          expect(instructions, contains('Polyglot Mobile'));
          expect(
            instructions,
            contains('polyglot_app, polyglot_plan, polyglot_phone_use'),
          );
          expect(instructions, contains(RichInlineCapabilities.compactSummary));
        } finally {
          await server.close();
        }

        final low = parseSanitizedInlineStyle(
          'color:#6366F1;opacity:0.01;font-size:0.1em;letter-spacing:-9px;background-color:#D97706',
          allowBackgroundColor: true,
        );
        expect(low.color, const Color(0xFF6366F1));
        expect(low.backgroundColor, const Color(0xFFD97706));
        expect(low.opacity, RichInlineCapabilities.minOpacity);
        expect(low.fontSizeScale, RichInlineCapabilities.minFontSizeScale);
        expect(low.letterSpacingPx, RichInlineCapabilities.minLetterSpacingPx);
        final high = parseSanitizedInlineStyle(
          'opacity:5.0;font-size:9.0em;letter-spacing:99px',
        );
        expect(high.opacity, RichInlineCapabilities.maxOpacity);
        expect(high.fontSizeScale, RichInlineCapabilities.maxFontSizeScale);
        expect(high.letterSpacingPx, RichInlineCapabilities.maxLetterSpacingPx);
        expect(
          isShimmerSpanAttributes(<String, String>{
            RichInlineCapabilities.shimmerEffectAttribute:
                RichInlineCapabilities.shimmerEffectValue,
          }),
          isTrue,
        );
        expect(
          RichInlineCapabilities.compactSummary,
          contains(RichInlineCapabilities.shimmerColorsAttribute),
        );
        expect(
          RichInlineCapabilities.compactSummary,
          contains(RichInlineCapabilities.shimmerSpeedAttribute),
        );
        expect(
          RichInlineCapabilities.compactSummary,
          contains(
            '${RichInlineCapabilities.minShimmerSpeed}-'
            '${RichInlineCapabilities.maxShimmerSpeed}',
          ),
        );
        final shimmerCfg = parseShimmerConfig(<String, String>{
          RichInlineCapabilities.shimmerEffectAttribute:
              RichInlineCapabilities.shimmerEffectValue,
          RichInlineCapabilities.shimmerColorsAttribute: '#6366F1,#EC4899',
          RichInlineCapabilities.shimmerSpeedAttribute: '9.0',
        });
        expect(shimmerCfg.customColors, const <Color>[
          Color(0xFF6366F1),
          Color(0xFFEC4899),
        ]);
        expect(shimmerCfg.speed, RichInlineCapabilities.maxShimmerSpeed);
      },
    );

    testWidgets(
      'all advertised inline HTML forms render cleanly in RichInlineMarkdown on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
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
              home: const Scaffold(
                body: RichInlineMarkdown(
                  data:
                      '<mark style="background-color:#D97706">Key point</mark> '
                      '<small>aside</small> '
                      '<span style="color:#6366F1;opacity:0.75;font-size:1.1em;letter-spacing:1px">accent</span> '
                      '<span data-effect="shimmer">sparkle</span> '
                      '<span data-effect="shimmer" data-colors="#6366F1,#EC4899,#F59E0B" data-speed="1.2">aurora</span>',
                  isRoomMode: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(RichInlineChiselMark), findsOneWidget);
        expect(find.byType(RichInlineShimmerText), findsNWidgets(2));
      },
    );
  });
}

final class _CustomLifecycleTestRunner extends BaseLifecycleHookRunner {
  _CustomLifecycleTestRunner({this.onEnd, this.startResult});
  final void Function(String sessionId)? onEnd;
  final SessionLifecycleHookResult? startResult;

  @override
  String get id => 'custom-lifecycle-test';

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) async => startResult;

  @override
  Future<void> onSessionEnd(SessionEndHookContext context) async {
    onEnd?.call(context.sessionId);
  }
}

final class _CustomProtocolTestRunner extends BaseLifecycleHookRunner {
  _CustomProtocolTestRunner({
    required this.runnerId,
    required this.subs,
    required this.handler,
  });
  final String runnerId;
  final List<HookSubscription> subs;
  final Future<HostHookResultPayload?> Function(HostHookInvokePayload invoke)
  handler;

  @override
  String get id => runnerId;

  @override
  List<HookSubscription> get protocolSubscriptions => subs;

  @override
  Future<HostHookResultPayload?> onProtocolHook(HostHookInvokePayload invoke) =>
      handler(invoke);
}
