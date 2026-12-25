import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/models.dart';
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

HostHookInvokePayload _beforePromptInvoke({
  required String sessionId,
  String invocationId = 'inv_1',
  String prompt = 'Hello agent',
  List<ContentBlock> blocks = const <ContentBlock>[],
  HookBranchScope branchScope = HookBranchScope.mainline,
  String? branchId,
}) {
  return HostHookInvokePayload(
    invocationId: invocationId,
    event: ProtocolHookEvent.beforePrompt,
    sessionId: sessionId,
    agentId: 'demo-acp',
    workspacePath: '/data/workspaces',
    branchScope: branchScope,
    branchId: branchId,
    timeoutMs: defaultBeforePromptHookTimeoutMs,
    failurePolicy: HookFailurePolicy.failOpen,
    prompt: prompt,
    blocks: blocks.isEmpty
        ? <ContentBlock>[TextContent(prompt)]
        : blocks,
  );
}

final class _FakeMcpDelegate implements PdaMcpDelegate {
  @override
  String get appVersion => '0.2.0-test';

  @override
  bool get isHubConnected => false;

  @override
  String get localDeviceName => 'Test Phone';

  @override
  String get localWorkspacesDir => '/data/workspaces';

  @override
  bool get showChainOfThought => false;

  @override
  bool showChainOfThoughtForSession(String? sessionId) => false;

  @override
  String get uiMode => 'room';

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
  }) async => HubRemoteSession(
    id: 'sess_new',
    nodeId: nodeId,
    title: title ?? 'Session',
    agentId: agentId ?? 'demo-acp',
    status: 'idle',
    workspacePath: workspacePath ?? localWorkspacesDir,
  );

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
  }) async => const <String, Object?>{'ok': true};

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
  }) async => const PdaMcpToolResult.ok(<String, Object?>{'ok': true});

  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async => null;
}

final class _DirectHttpOverrides extends HttpOverrides {}

Future<Map<String, Object?>> _postRpc(
  Uri uri, {
  required String token,
  required Map<String, Object?> body,
}) => HttpOverrides.runWithHttpOverrides(() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    expect(resp.statusCode, HttpStatus.ok);
    return (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}, _DirectHttpOverrides());

void main() {
  group('MobileCapabilityBootstrapHook & MobileSessionHookPipeline', () {
    test(
      'injects compact one-shot envelope on turn 1 via blocks only (prompt null) '
      'and passes turns 2+ straight through',
      () async {
        final hook = MobileCapabilityBootstrapHook(
          mountedMcpServerNamesProvider: () => const <String>[
            'polyglot_app',
            'polyglot_plan',
          ],
        );
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[hook],
        );

        await pipeline.runSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess_1',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
            supportsSystemPrompt: false,
          ),
        );
        expect(hook.isArmed('sess_1'), isTrue);

        // Turn 1: injects envelope into blocks ONLY, leaving prompt null so the
        // visible user chat bubble stays completely clean.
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
        expect(turn1.blocks, isNotNull);
        expect(turn1.blocks!.length, 1);

        final injectedText = (turn1.blocks!.first as TextContent).text;
        expect(injectedText, startsWith('<polyglot_session_context>\n'));
        expect(injectedText, contains('Client: Polyglot Mobile.'));
        expect(injectedText, contains('polyglot_app, polyglot_plan'));
        expect(injectedText, contains(RichInlineCapabilities.compactSummary));
        expect(injectedText, endsWith('</polyglot_session_context>\n\nFix the failing test'));
        expect(hook.isArmed('sess_1'), isFalse);

        // Turn 2 & Turn 3: zero per-turn injection (KV-cache friendly).
        for (var i = 2; i <= 3; i++) {
          final next = await pipeline.evaluateProtocolHook(
            _beforePromptInvoke(
              sessionId: 'sess_1',
              invocationId: 'inv_$i',
              prompt: 'Follow-up turn $i',
            ),
          );
          expect(next.action, HookAction.continueAction);
          expect(next.prompt, isNull);
          expect(next.blocks, isNull);
          expect(next.toJson().containsKey('prompt'), isFalse);
          expect(next.toJson().containsKey('blocks'), isFalse);
        }
      },
    );

    test('preserves non-text attachment blocks (image + text and image-only)', () async {
      final hook = MobileCapabilityBootstrapHook();
      final pipeline = MobileSessionHookPipeline(
        runners: <LifecycleHookRunner>[hook],
      );

      await pipeline.runSessionStart(
        const SessionLifecycleContext(
          sessionId: 'sess_img_text',
          agentId: 'demo-acp',
          workspacePath: '/data/workspaces',
        ),
      );

      const imageBlock = ImageContent(
        data: 'aGVsbG8=',
        mimeType: 'image/png',
      );
      final withText = await pipeline.evaluateProtocolHook(
        _beforePromptInvoke(
          sessionId: 'sess_img_text',
          prompt: 'Describe this screenshot',
          blocks: <ContentBlock>[
            imageBlock,
            const TextContent('Describe this screenshot'),
          ],
        ),
      );
      expect(withText.prompt, isNull);
      expect(withText.blocks, isNotNull);
      expect(withText.blocks!.length, 2);
      expect(withText.blocks![0], isA<ImageContent>());
      expect(
        (withText.blocks![1] as TextContent).text,
        contains('<polyglot_session_context>'),
      );
      expect(
        (withText.blocks![1] as TextContent).text,
        endsWith('Describe this screenshot'),
      );

      // Image-only prompt (no text block): prepends a text block before image.
      await pipeline.runSessionStart(
        const SessionLifecycleContext(
          sessionId: 'sess_img_only',
          agentId: 'demo-acp',
          workspacePath: '/data/workspaces',
        ),
      );
      final imageOnly = await pipeline.evaluateProtocolHook(
        _beforePromptInvoke(
          sessionId: 'sess_img_only',
          prompt: '',
          blocks: <ContentBlock>[imageBlock],
        ),
      );
      expect(imageOnly.blocks, isNotNull);
      expect(imageOnly.blocks!.length, 2);
      expect(imageOnly.blocks![0], isA<TextContent>());
      expect(
        (imageOnly.blocks![0] as TextContent).text,
        contains('<polyglot_session_context>'),
      );
      expect(imageOnly.blocks![1], isA<ImageContent>());
    });

    test('ignores side-branch before_prompt without disarming mainline', () async {
      final hook = MobileCapabilityBootstrapHook();
      final pipeline = MobileSessionHookPipeline(
        runners: <LifecycleHookRunner>[hook],
      );
      await pipeline.runSessionStart(
        const SessionLifecycleContext(
          sessionId: 'sess_branch',
          agentId: 'demo-acp',
          workspacePath: '/data/workspaces',
        ),
      );

      final side = await pipeline.evaluateProtocolHook(
        _beforePromptInvoke(
          sessionId: 'sess_branch',
          invocationId: 'inv_side',
          prompt: 'Side branch query',
          branchScope: HookBranchScope.sideBranch,
          branchId: 'br_1',
        ),
      );
      expect(side.blocks, isNull);
      expect(hook.isArmed('sess_branch'), isTrue);

      final mainline = await pipeline.evaluateProtocolHook(
        _beforePromptInvoke(
          sessionId: 'sess_branch',
          invocationId: 'inv_main',
          prompt: 'Mainline query',
        ),
      );
      expect(mainline.blocks, isNotNull);
      expect(hook.isArmed('sess_branch'), isFalse);
    });

    test(
      're-arms once after completed compaction (deduped by entryId) '
      'and after provider switch',
      () async {
        final hook = MobileCapabilityBootstrapHook();
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[hook],
        );
        await pipeline.runSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess_compact',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );

        // Consume turn 1.
        final t1 = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(sessionId: 'sess_compact', invocationId: 'i1'),
        );
        expect(t1.blocks, isNotNull);
        expect(hook.isArmed('sess_compact'), isFalse);

        // Completed compaction re-arms once.
        pipeline.notifyCompactionCompleted(
          'sess_compact',
          compactionEntryId: 'cmp_1',
        );
        expect(hook.isArmed('sess_compact'), isTrue);

        final postCompact = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(sessionId: 'sess_compact', invocationId: 'i2'),
        );
        expect(postCompact.blocks, isNotNull);
        expect(hook.isArmed('sess_compact'), isFalse);

        // Duplicate entry_update for the same compaction ID must NOT re-arm.
        pipeline.notifyCompactionCompleted(
          'sess_compact',
          compactionEntryId: 'cmp_1',
        );
        expect(hook.isArmed('sess_compact'), isFalse);

        // A second distinct compaction ID re-arms once again.
        pipeline.notifyCompactionCompleted(
          'sess_compact',
          compactionEntryId: 'cmp_2',
        );
        expect(hook.isArmed('sess_compact'), isTrue);
        await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(sessionId: 'sess_compact', invocationId: 'i3'),
        );
        expect(hook.isArmed('sess_compact'), isFalse);

        // Provider switch re-arms once.
        pipeline.notifyProviderSwitched('sess_compact');
        expect(hook.isArmed('sess_compact'), isTrue);
        final postSwitch = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(sessionId: 'sess_compact', invocationId: 'i4'),
        );
        expect(postSwitch.blocks, isNotNull);
        expect(hook.isArmed('sess_compact'), isFalse);

        // SessionEnd clears tracked state.
        await pipeline.runSessionEnd(
          const SessionEndHookContext(
            sessionId: 'sess_compact',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_compact'), isFalse);
      },
    );

    test(
      'hydrate disarms sessions with existing transcript, arms empty ones, '
      'and seeds seen compaction IDs',
      () async {
        final hasHistory = <String, bool>{
          'sess_existing': true,
          'sess_empty': false,
        };
        final hook = MobileCapabilityBootstrapHook(
          hasExistingTranscriptProvider: (sid) => hasHistory[sid] ?? false,
        );
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[hook],
        );

        pipeline.seedSeenCompactions('sess_existing', const <String>['cmp_old']);
        await pipeline.runSessionHydrate(
          const SessionLifecycleContext(
            sessionId: 'sess_existing',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_existing'), isFalse);

        // Resumed conversation skips turn injection.
        final resumed = await pipeline.evaluateProtocolHook(
          _beforePromptInvoke(sessionId: 'sess_existing', invocationId: 'r1'),
        );
        expect(resumed.blocks, isNull);

        // Replayed old compaction ID does NOT re-arm.
        pipeline.notifyCompactionCompleted(
          'sess_existing',
          compactionEntryId: 'cmp_old',
        );
        expect(hook.isArmed('sess_existing'), isFalse);

        // Empty hydrated session still gets one-shot bootstrap on first turn.
        await pipeline.runSessionHydrate(
          const SessionLifecycleContext(
            sessionId: 'sess_empty',
            agentId: 'demo-acp',
            workspacePath: '/data/workspaces',
          ),
        );
        expect(hook.isArmed('sess_empty'), isTrue);
      },
    );

    test('envelope stays compact (~80-120 tokens) and vendor-neutral', () {
      final hook = MobileCapabilityBootstrapHook(
        mountedMcpServerNamesProvider: () => const <String>[
          'polyglot_app',
          'polyglot_plan',
          'polyglot_phone_use',
        ],
      );
      final envelope = hook.buildCapabilityEnvelope();
      // Ultra-compact budget: <= 520 characters (~80-120 tokens).
      expect(envelope.length, lessThanOrEqualTo(520));
      expect(envelope, contains('<polyglot_session_context>'));
      expect(envelope, contains('</polyglot_session_context>'));
      expect(envelope, contains('polyglot_app, polyglot_plan, polyglot_phone_use'));
      expect(envelope, contains('<mark> or <mark style="background-color:#HEX">'));
      expect(envelope, contains('<small>'));
      expect(envelope, contains('data-effect="shimmer"'));
      expect(envelope, contains('opacity:0.25-1.0'));
      expect(envelope, contains('font-size:0.75-1.35em'));
      expect(envelope, contains('letter-spacing:-0.5-3.0px'));
    });
  });

  group('LocalAcpdService ADR 0008 wire integration', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('polyglot_cap_hook_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'attaches hookSubscriptions on session.create, responds to '
      'host.hook.invoke with blocks-only host.hook.result, re-arms only on '
      'completed mainline compaction, and keeps visible user transcript clean',
      () async {
        final sent = <HubEnvelope>[];
        final engineEvents = StreamController<Map<String, Object?>>.broadcast();
        var exposePhoneUse = false;

        final service = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              final sid = env.payload['sessionId'] as String;
              engineEvents.add(<String, Object?>{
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
                    'title': 'Hook Test Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': p.join(tempDir.path, 'workspaces'),
                  },
                },
              });
            } else if (env.type == HubMessageType.sessionSwitchProvider) {
              engineEvents.add(<String, Object?>{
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
          testEngineEvents: engineEvents.stream,
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tempDir.path, 'runtime'),
            workspacesDir: p.join(tempDir.path, 'workspaces'),
          ),
        );
        service.setMountedMcpServerNamesProvider(
          () => <String>[
            'polyglot_app',
            'polyglot_plan',
            if (exposePhoneUse) 'polyglot_phone_use',
          ],
        );

        await service.init();
        final created = await service.createSession(agentId: 'demo-acp');

        // 1. Verify `session.create` includes ADR 0008 `hookSubscriptions`.
        final createEnv = sent.singleWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        final subs = createEnv.payload['hookSubscriptions'] as List<Object?>?;
        expect(subs, isNotNull);
        expect(subs!.length, 1);
        final sub0 = (subs.first! as Map<Object?, Object?>).cast<String, Object?>();
        expect(sub0['event'], 'before_prompt');
        expect(sub0['failurePolicy'], 'fail_open');

        // 2. Simulate inbound `host.hook.invoke` on turn 1.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_1',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_turn_1',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'List my projects',
            'blocks': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'List my projects'},
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final hookResults1 = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .toList();
        expect(hookResults1.length, 1);
        expect(hookResults1.first.correlationId, 'evt_hook_1');
        expect(hookResults1.first.payload['invocationId'], 'inv_turn_1');
        expect(hookResults1.first.payload['action'], 'continue');
        expect(hookResults1.first.payload.containsKey('prompt'), isFalse);
        final blocks1 = hookResults1.first.payload['blocks'] as List<Object?>?;
        expect(blocks1, isNotNull);
        final text1 =
            ((blocks1!.first! as Map<Object?, Object?>)['text'] as String);
        expect(text1, contains('<polyglot_session_context>'));
        expect(text1, contains('polyglot_app, polyglot_plan'));
        expect(text1, isNot(contains('polyglot_phone_use')));
        expect(text1, endsWith('List my projects'));

        // 3. Verify visible user transcript mirror receives clean user text
        //    (no `<polyglot_session_context>` pollution).
        final mirrors = PdaSessionMirrorStore(
          findKnownSessionHeader: (_, _) => created,
          onRequestResync: (_, _, _) {},
        );
        mirrors.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': created.id,
              'seq': 1,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'u_1',
                    'type': 'user_prompt',
                    'text': 'List my projects',
                  },
                },
              ],
            },
          ),
        );
        final mirror = mirrors.mirrorFor(kLocalPhoneNodeId, created.id);
        expect(mirror, isNotNull);
        expect(mirror!.entries.length, 1);
        expect(mirror.entries.first.text, 'List my projects');
        expect(
          mirror.entries.first.text,
          isNot(contains('<polyglot_session_context>')),
        );
        mirrors.dispose();

        // 4. Turn 2 passes through cleanly without re-injecting.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_2',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_turn_2',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'Second turn',
            'blocks': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'Second turn'},
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final hookResult2 = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .last;
        expect(hookResult2.payload['invocationId'], 'inv_turn_2');
        expect(hookResult2.payload.containsKey('prompt'), isFalse);
        expect(hookResult2.payload.containsKey('blocks'), isFalse);

        // 5. Cancelled and side-branch compactions MUST NOT re-arm.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_cmp_cancel',
          'type': HubMessageType.sessionDelta,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': created.id,
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_update',
                'entryId': 'cmp_cancel',
                'entry': <String, Object?>{
                  'id': 'cmp_cancel',
                  'type': 'compaction',
                  'status': 'cancelled',
                },
              },
              <String, Object?>{
                'op': 'entry_update',
                'entryId': 'cmp_side',
                'entry': <String, Object?>{
                  'id': 'cmp_side',
                  'type': 'compaction',
                  'branchId': 'br_side_1',
                  'status': 'completed',
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 6. Completed mainline compaction re-arms ONCE (and picks up newly
        //    enabled `polyglot_phone_use` dynamically).
        exposePhoneUse = true;
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_cmp_done',
          'type': HubMessageType.sessionDelta,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': created.id,
            'seq': 3,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_update',
                'entryId': 'cmp_main_1',
                'entry': <String, Object?>{
                  'id': 'cmp_main_1',
                  'type': 'compaction',
                  'status': 'completed',
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_3',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_post_compact',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'After compaction',
            'blocks': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'After compaction'},
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final hookResult3 = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .last;
        expect(hookResult3.payload['invocationId'], 'inv_post_compact');
        final blocks3 = hookResult3.payload['blocks'] as List<Object?>?;
        expect(blocks3, isNotNull);
        final text3 =
            ((blocks3!.first! as Map<Object?, Object?>)['text'] as String);
        expect(text3, contains('polyglot_app, polyglot_plan, polyglot_phone_use'));

        // 7. Provider switch re-arms once.
        await service.switchSessionProvider(
          sessionId: created.id,
          targetAgentId: 'other-acp',
        );
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_hook_4',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_post_switch',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'other-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'After switch',
            'blocks': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'After switch'},
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final hookResult4 = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .last;
        expect(hookResult4.payload['invocationId'], 'inv_post_switch');
        expect(hookResult4.payload['blocks'], isNotNull);

        service.dispose();
        await engineEvents.close();
      },
    );

    test(
      'attaches hookSubscriptions on session.hydrate and seeds existing '
      'completed compaction IDs without re-injecting on hydrated transcripts',
      () async {
        final store = LocalSessionStore();
        final sessionsDir = p.join(tempDir.path, 'local_sessions');
        store.configureDirectory(sessionsDir);
        store.recordCreatedSession(
          HubRemoteSession(
            id: 'sess_persisted',
            nodeId: kLocalPhoneNodeId,
            title: 'Persisted Session',
            agentId: 'demo-acp',
            status: 'idle',
            workspacePath: p.join(tempDir.path, 'workspaces'),
          ),
        );
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess_persisted',
              'entries': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'u_old',
                  'type': 'user_message',
                  'content': 'Earlier question',
                },
                <String, Object?>{
                  'id': 'cmp_persisted',
                  'type': 'compaction',
                  'status': 'completed',
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        final sent = <HubEnvelope>[];
        final engineEvents = StreamController<Map<String, Object?>>.broadcast();
        final service = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == LocalHubMessageType.sessionHydrate) {
              engineEvents.add(<String, Object?>{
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
          testEngineEvents: engineEvents.stream,
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tempDir.path, 'runtime'),
            workspacesDir: p.join(tempDir.path, 'workspaces'),
          ),
        );

        await service.init();

        final hydrateEnv = sent.singleWhere(
          (e) => e.type == LocalHubMessageType.sessionHydrate,
        );
        expect(hydrateEnv.payload['sessionId'], 'sess_persisted');
        final subs = hydrateEnv.payload['hookSubscriptions'] as List<Object?>?;
        expect(subs, isNotNull);
        expect(subs!.length, 1);

        // Next prompt on resumed session must NOT re-inject.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_hydrated_turn',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_hydrated',
            'event': 'before_prompt',
            'sessionId': 'sess_persisted',
            'agentId': 'demo-acp',
            'branchScope': 'mainline',
            'timeoutMs': 2000,
            'failurePolicy': 'fail_open',
            'prompt': 'Resume work',
            'blocks': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'Resume work'},
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final result = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .single;
        expect(result.payload.containsKey('blocks'), isFalse);

        service.dispose();
        await engineEvents.close();
      },
    );
  });

  group('PdaMcpServer initialize.instructions companion', () {
    test('exposes concise instructions with mounted servers & rich HTML spec', () async {
      final phoneUse = PhoneUseService();
      phoneUse.setEnabled(true);
      final server = PdaMcpServer(
        delegate: _FakeMcpDelegate(),
        phoneUseService: phoneUse,
      );
      await server.ensureStarted();
      try {
        final uri = Uri.parse('http://127.0.0.1:${server.port}/mcp');
        final resp = await _postRpc(
          uri,
          token: server.authTokenForTesting!,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': <String, Object?>{'protocolVersion': '2025-06-18'},
          },
        );
        final result = (resp['result']! as Map<Object?, Object?>)
            .cast<String, Object?>();
        final instructions = result['instructions'] as String?;
        expect(instructions, isNotNull);
        expect(instructions, contains('Polyglot Mobile'));
        expect(
          instructions,
          contains('polyglot_app, polyglot_plan, polyglot_phone_use'),
        );
        expect(instructions, contains(RichInlineCapabilities.compactSummary));
      } finally {
        await server.close();
      }
    });
  });

  group('RichInlineCapabilities SoT sync with RichInlineMarkdown', () {
    test('sanitizer bounds and shimmer attributes match RichInlineCapabilities', () {
      final clampedLow = parseSanitizedInlineStyle(
        'color:#6366F1;opacity:0.01;font-size:0.1em;letter-spacing:-9px;background-color:#D97706',
        allowBackgroundColor: true,
      );
      expect(clampedLow.color, const Color(0xFF6366F1));
      expect(clampedLow.backgroundColor, const Color(0xFFD97706));
      expect(clampedLow.opacity, RichInlineCapabilities.minOpacity);
      expect(clampedLow.fontSizeScale, RichInlineCapabilities.minFontSizeScale);
      expect(
        clampedLow.letterSpacingPx,
        RichInlineCapabilities.minLetterSpacingPx,
      );

      final clampedHigh = parseSanitizedInlineStyle(
        'opacity:5.0;font-size:9.0em;letter-spacing:99px',
      );
      expect(clampedHigh.opacity, RichInlineCapabilities.maxOpacity);
      expect(
        clampedHigh.fontSizeScale,
        RichInlineCapabilities.maxFontSizeScale,
      );
      expect(
        clampedHigh.letterSpacingPx,
        RichInlineCapabilities.maxLetterSpacingPx,
      );

      expect(
        isShimmerSpanAttributes(<String, String>{
          RichInlineCapabilities.shimmerEffectAttribute:
              RichInlineCapabilities.shimmerEffectValue,
        }),
        isTrue,
      );
    });

    testWidgets('all advertised inline HTML forms render cleanly in RichInlineMarkdown', (
      tester,
    ) async {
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
                    '<span data-effect="shimmer">sparkle</span>',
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
      expect(find.byType(RichInlineShimmerText), findsOneWidget);
    });
  });

  group('Review regression & edge-case coverage', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('polyglot_hook_reg_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'handles omitted/empty blocks (primary acpd-core plain-text wire shape), '
      'malformed payloads, relay provider_handoff, provider_unchanged, '
      'snapshot resync, createSession failure cleanup, and deleteSession',
      () async {
        final sent = <HubEnvelope>[];
        final engineEvents = StreamController<Map<String, Object?>>.broadcast();
        final endedSessionIds = <String>[];

        final observerRunner = _CustomLifecycleTestRunner(
          onEnd: endedSessionIds.add,
          startResult: const SessionLifecycleHookResult(
            systemPromptBlocks: <String>['Extra host note'],
            envOverrides: <String, String>{'POLYGLOT_TEST': '1'},
          ),
        );
        final bootstrapHook = MobileCapabilityBootstrapHook();
        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[bootstrapHook, observerRunner],
        );

        var failNextCreate = false;
        var switchDetail = 'provider_unchanged';

        final service = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          hookPipeline: pipeline,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              if (failNextCreate) {
                engineEvents.add(<String, Object?>{
                  'version': 1,
                  'id': 'err_${env.id}',
                  'type': HubMessageType.error,
                  'timestamp': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': const <String, Object?>{
                    'code': 'spawn_failed',
                    'message': 'synthetic failure',
                  },
                });
                return;
              }
              final sid = env.payload['sessionId'] as String;
              engineEvents.add(<String, Object?>{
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
                    'title': 'Regression Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': p.join(tempDir.path, 'workspaces'),
                  },
                },
              });
            } else if (env.type == HubMessageType.sessionSwitchProvider) {
              engineEvents.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': <String, Object?>{
                  'ok': true,
                  'detail': switchDetail,
                },
              });
            } else if (env.type == LocalHubMessageType.sessionDelete) {
              engineEvents.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': const <String, Object?>{'ok': true},
              });
            }
          },
          testEngineEvents: engineEvents.stream,
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tempDir.path, 'runtime'),
            workspacesDir: p.join(tempDir.path, 'workspaces'),
          ),
        );

        await service.init();

        // 1. Failed createSession cleans up armed sessionId via SessionEnd.
        failNextCreate = true;
        await expectLater(
          service.createSession(agentId: 'demo-acp'),
          throwsA(isA<HubRelayException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(endedSessionIds, hasLength(1));
        expect(bootstrapHook.isArmed(endedSessionIds.first), isFalse);

        // 2. Successful createSession forwards systemPrompt & envOverrides.
        failNextCreate = false;
        final created = await service.createSession(agentId: 'demo-acp');
        final createEnv = sent
            .where((e) => e.type == HubMessageType.sessionCreate)
            .last;
        expect(
          createEnv.payload['envOverrides'],
          const <String, String>{'POLYGLOT_TEST': '1'},
        );
        final sp = createEnv.payload['systemPrompt'] as Map<Object?, Object?>?;
        expect(sp?['mode'], 'append');
        expect(sp?['text'], contains('Extra host note'));

        // 3. Primary acpd-core wire shape: `blocks` key OMITTED on plain-text prompt.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_plain_1',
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
            'prompt': 'Plain text without blocks key',
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final plainRes = sent
            .where((e) => e.type == HubMessageType.hostHookResult)
            .last;
        expect(plainRes.payload['invocationId'], 'inv_plain_1');
        expect(plainRes.payload['action'], 'continue');
        expect(plainRes.payload.containsKey('prompt'), isFalse);
        final plainBlocks = plainRes.payload['blocks'] as List<Object?>?;
        expect(plainBlocks, hasLength(1));
        final plainText =
            (plainBlocks!.first! as Map<Object?, Object?>)['text'] as String;
        expect(plainText, contains('<polyglot_session_context>'));
        expect(plainText, endsWith('Plain text without blocks key'));
        expect(bootstrapHook.isArmed(created.id), isFalse);

        // 4. Malformed `blocks` element inside `host.hook.invoke` MUST reply
        //    immediately honoring `fail_open` and `fail_closed` (never stall).
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_bad_open',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_bad_open',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'failurePolicy': 'fail_open',
            'blocks': <Object?>[
              <String, Object?>{'type': 'text'}, // missing required `text`
            ],
          },
        });
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_bad_closed',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_bad_closed',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'demo-acp',
            'failurePolicy': 'fail_closed',
            'blocks': <Object?>[
              <String, Object?>{'type': 'text'},
            ],
          },
        });
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_bad_types',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_bad_types',
            'event': 123,
            'sessionId': created.id,
            'failurePolicy': const <String, Object?>{},
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final badOpen = sent.singleWhere(
          (e) =>
              e.type == HubMessageType.hostHookResult &&
              e.payload['invocationId'] == 'inv_bad_open',
        );
        expect(badOpen.payload['action'], 'continue');
        expect(badOpen.payload['error'], isNotNull);
        final badClosed = sent.singleWhere(
          (e) =>
              e.type == HubMessageType.hostHookResult &&
              e.payload['invocationId'] == 'inv_bad_closed',
        );
        expect(badClosed.payload['action'], 'reject');
        expect(badClosed.payload['error'], isNotNull);
        final badTypes = sent.singleWhere(
          (e) =>
              e.type == HubMessageType.hostHookResult &&
              e.payload['invocationId'] == 'inv_bad_types',
        );
        expect(badTypes.payload['action'], 'continue');
        expect(badTypes.payload['error'], isNotNull);

        // 5. No-op local switch (`provider_unchanged`) MUST NOT re-arm.
        switchDetail = 'provider_unchanged';
        await service.switchSessionProvider(
          sessionId: created.id,
          targetAgentId: 'demo-acp',
        );
        expect(bootstrapHook.isArmed(created.id), isFalse);

        // 6. Relay-forwarded provider switch (observed via mainline
        //    `provider_handoff` delta) re-arms ONCE and dedupes by entryId.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_handoff_1',
          'type': HubMessageType.sessionDelta,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': created.id,
            'seq': 10,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'handoff_1',
                  'type': 'provider_handoff',
                  'fromAgentId': 'demo-acp',
                  'toAgentId': 'other-acp',
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(bootstrapHook.isArmed(created.id), isTrue);

        // Consume post-handoff injection.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_after_handoff',
          'type': HubMessageType.hostHookInvoke,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'invocationId': 'inv_after_handoff',
            'event': 'before_prompt',
            'sessionId': created.id,
            'agentId': 'other-acp',
            'prompt': 'Continue after remote switch',
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(bootstrapHook.isArmed(created.id), isFalse);

        // 7. Compaction completion recovered via `session.snapshot` resync
        //    re-arms ONCE for unseen ID while ignoring already-seen handoff_1.
        engineEvents.add(<String, Object?>{
          'version': 1,
          'id': 'evt_snap_resync',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': created.id,
            'entries': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'handoff_1',
                'type': 'provider_handoff',
                'fromAgentId': 'demo-acp',
                'toAgentId': 'other-acp',
              },
              <String, Object?>{
                'id': 'cmp_snap_1',
                'type': 'compaction',
                'status': 'completed',
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(bootstrapHook.isArmed(created.id), isTrue);

        // 8. deleteSession fires SessionEnd and clears state.
        await service.deleteSession(created.id);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(endedSessionIds, contains(created.id));
        expect(bootstrapHook.isArmed(created.id), isFalse);

        service.dispose();
        await engineEvents.close();
      },
    );

    test(
      'MobileSessionHookPipeline enforces fail_closed, timeout, multi-runner '
      'chaining, and on_permission_request decisions',
      () async {
        final slowFailClosed = _CustomProtocolTestRunner(
          runnerId: 'slow-guard',
          subs: const <HookSubscription>[
            HookSubscription(
              event: ProtocolHookEvent.beforePrompt,
              timeoutMs: 50,
              failurePolicy: HookFailurePolicy.failClosed,
            ),
            HookSubscription(
              event: ProtocolHookEvent.onPermissionRequest,
              timeoutMs: 50,
              failurePolicy: HookFailurePolicy.failClosed,
            ),
          ],
          handler: (invoke) async {
            if (invoke.event == ProtocolHookEvent.onPermissionRequest) {
              return HostHookResultPayload(
                invocationId: invoke.invocationId,
                sessionId: invoke.sessionId,
                action: HookAction.deny,
                reason: 'blocked by policy',
              );
            }
            await Future<void>.delayed(const Duration(milliseconds: 120));
            return null;
          },
        );

        final pipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[slowFailClosed],
        );

        final timedOut = await pipeline.evaluateProtocolHook(
          HostHookInvokePayload(
            invocationId: 'inv_to',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'sess_p',
            agentId: 'demo-acp',
            timeoutMs: 50,
            failurePolicy: HookFailurePolicy.failClosed,
            prompt: 'hello',
          ),
        );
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

        // Multi-runner chaining: first mutates blocks, second appends tag.
        final chainA = _CustomProtocolTestRunner(
          runnerId: 'chain-a',
          subs: const <HookSubscription>[
            HookSubscription(event: ProtocolHookEvent.beforePrompt),
          ],
          handler: (invoke) async => HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.continueAction,
            blocks: <ContentBlock>[
              TextContent('A:${invoke.prompt ?? ''}'),
            ],
          ),
        );
        final chainB = _CustomProtocolTestRunner(
          runnerId: 'chain-b',
          subs: const <HookSubscription>[
            HookSubscription(event: ProtocolHookEvent.beforePrompt),
          ],
          handler: (invoke) async {
            final prev = (invoke.blocks.first as TextContent).text;
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.continueAction,
              blocks: <ContentBlock>[TextContent('$prev|B')],
            );
          },
        );
        final chainedPipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[chainA, chainB],
        );
        final chained = await chainedPipeline.evaluateProtocolHook(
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
  Future<HostHookResultPayload?> onProtocolHook(
    HostHookInvokePayload invoke,
  ) => handler(invoke);
}
