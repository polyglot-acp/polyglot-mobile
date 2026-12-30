import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/home/home_session_models.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapHomeApp({
  required PdaController controller,
  Brightness brightness = Brightness.dark,
  double textScale = 1.0,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: NodesSessionsScreen(controller: controller),
    ),
  );
}

Future<
  ({
    Directory dir,
    MemoryPdaSettingsStore settingsStore,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createHomeRig({
  required List<HubRemoteAgent> localAgents,
  List<HubRemoteProject> localProjects = const <HubRemoteProject>[],
  List<HubNodeInfo> extraRemoteNodes = const <HubNodeInfo>[],
  Map<String, String> initialPreferredAgentByNode = const <String, String>{},
}) async {
  final dir = Directory.systemTemp.createTempSync('home_provider_capsule_');
  final localNode = HubNodeInfo(
    nodeId: kLocalPhoneNodeId,
    name: kLocalPhoneNodeName,
    kind: 'local',
    platform: 'android',
    arch: 'aarch64',
    online: true,
    agents: localAgents,
    projects: localProjects,
  );
  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: 'created-provider-sess-1',
  );
  final bridge = FakeVoiceAudioBridge();
  final settingsStore = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'pgt_example0001',
      deviceName: 'Pixel Test',
      uiMode: PdaSettings.uiModeStudio,
      preferredAgentByNode: initialPreferredAgentByNode,
    ),
  );
  final controller = PdaController(
    settingsStore: settingsStore,
    localAcpdService: harness.service,
    voiceStore: PdaVoiceStore(directoryProvider: () async => dir),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  if (extraRemoteNodes.isNotEmpty) {
    controller.setNodesForTesting(<HubNodeInfo>[localNode, ...extraRemoteNodes]);
  }
  return (
    dir: dir,
    settingsStore: settingsStore,
    harness: harness,
    bridge: bridge,
    controller: controller,
  );
}

void _disposeRig(
  ({
    Directory dir,
    MemoryPdaSettingsStore settingsStore,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
  rig,
) {
  PaintingBinding.instance.imageCache.clear();
  rig.controller.dispose();
  rig.bridge.dispose();
  rig.harness.dispose();
  if (rig.dir.existsSync()) {
    try {
      rig.dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Ignore transient Windows temp directory lock during cleanup.
    }
  }
}

void main() {
  group('Per-node default provider persistence & target resolution', () {
    test(
      'per-node independence survives PdaSettings JSON round-trip and controller reload',
      () async {
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        await controller.setPreferredAgentForNode(kLocalPhoneNodeId, 'claude');
        await controller.setPreferredAgentForNode('node-pc', 'agy');

        expect(controller.preferredAgentForNode(kLocalPhoneNodeId), 'claude');
        expect(controller.preferredAgentForNode('node-pc'), 'agy');

        // Round-trip through real JSON encoding/decoding.
        final encoded = jsonEncode(store.current.toJson());
        final decoded = PdaSettings.fromJson(
          (jsonDecode(encoded) as Map<Object?, Object?>).map(
            (k, v) => MapEntry(k.toString(), v),
          ),
        );
        expect(decoded.preferredAgentForNode(kLocalPhoneNodeId), 'claude');
        expect(decoded.preferredAgentForNode('node-pc'), 'agy');

        // Reload into a fresh controller instance and verify per-node target resolution.
        final reloadedStore = MemoryPdaSettingsStore(decoded);
        final reloaded = PdaController(
          settingsStore: reloadedStore,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(reloaded.dispose);
        await reloaded.init(autoConnect: false);

        const nodes = <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
              HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
            ],
          ),
          HubNodeInfo(
            nodeId: 'node-pc',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
              HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            ],
          ),
        ];

        final phoneTarget = HomeOmnibarTarget.resolve(
          nodes: nodes,
          preferredNodeFilter: kLocalPhoneNodeId,
          preferredAgentByNode: reloaded.settings.preferredAgentByNode,
        );
        final desktopTarget = HomeOmnibarTarget.resolve(
          nodes: nodes,
          preferredNodeFilter: 'node-pc',
          preferredAgentByNode: reloaded.settings.preferredAgentByNode,
        );

        expect(phoneTarget!.agentId, 'claude');
        expect(phoneTarget.placeholderText, 'Phone · Claude · Ask…');
        expect(desktopTarget!.agentId, 'agy');
        expect(desktopTarget.placeholderText, 'Workstation · AGY · Ask…');

        // Clearing desktop preference keeps phone preference intact.
        await reloaded.setPreferredAgentForNode('node-pc', null);
        expect(reloaded.preferredAgentForNode(kLocalPhoneNodeId), 'claude');
        expect(reloaded.preferredAgentForNode('node-pc'), isNull);
      },
    );

    test(
      'HomeOmnibarTarget.resolve falls back cleanly when saved provider is uninstalled or missing',
      () {
        const uninstalledPreferredNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'claude', name: 'Claude', installed: false),
            HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            HubRemoteAgent(id: 'codex', name: 'Codex', installed: true),
          ],
        );

        final fallbackFromUninstalled = HomeOmnibarTarget.resolve(
          nodes: const <HubNodeInfo>[uninstalledPreferredNode],
          preferredAgentByNode: const <String, String>{
            kLocalPhoneNodeId: 'claude',
          },
        );
        expect(fallbackFromUninstalled, isNotNull);
        expect(fallbackFromUninstalled!.agentId, 'agy');
        expect(fallbackFromUninstalled.agentName, 'AGY');

        final fallbackFromMissing = HomeOmnibarTarget.resolve(
          nodes: const <HubNodeInfo>[uninstalledPreferredNode],
          preferredAgentByNode: const <String, String>{
            kLocalPhoneNodeId: 'removed-engine',
          },
        );
        expect(fallbackFromMissing!.agentId, 'agy');

        // If selected.agentId became uninstalled, prefer saved installed default
        // before falling back to first installed.
        const staleSelected = HomeOmnibarTarget(
          nodeId: kLocalPhoneNodeId,
          nodeName: 'Phone',
          isLocal: true,
          agentId: 'claude',
          agentName: 'Claude',
        );
        final fallbackToPreferredInstalled = HomeOmnibarTarget.resolve(
          nodes: const <HubNodeInfo>[uninstalledPreferredNode],
          selected: staleSelected,
          preferredAgentByNode: const <String, String>{
            kLocalPhoneNodeId: 'codex',
          },
        );
        expect(fallbackToPreferredInstalled!.agentId, 'codex');
        expect(fallbackToPreferredInstalled.agentName, 'Codex');
      },
    );
  });

  group('Home Target Constellation Provider Capsule UI & dispatch', () {
    testWidgets(
      'selecting a Provider pill persists per-node default, preserves project across Constellation & Projects overlay, and dispatches exact agentId on NEW CHAT',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(
          localAgents: const <HubRemoteAgent>[
            HubRemoteAgent(
              id: 'agy',
              name: 'AGY',
              installed: true,
              authStatus: 'signed_in',
            ),
            HubRemoteAgent(
              id: 'claude',
              name: 'Claude',
              installed: true,
              authStatus: 'signed_in',
            ),
          ],
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(id: 'p-alpha', rootPath: '/w/alpha', displayName: 'Alpha'),
            HubRemoteProject(id: 'p-beta', rootPath: '/w/beta', displayName: 'Beta'),
          ],
          extraRemoteNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: 'node-single',
              name: 'SingleBox',
              kind: 'desktop',
              online: true,
              agents: <HubRemoteAgent>[
                HubRemoteAgent(id: 'only-one', name: 'OnlyOne', installed: true),
              ],
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final textFieldFinder = find.byKey(
          const ValueKey<String>('home-omnibar-text-field'),
        );
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · AGY · Ask…',
        );

        // 1. Swipe up to open Target Constellation and pick project Alpha first.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('home-target-provider-row-$kLocalPhoneNodeId'),
          ),
          findsOneWidget,
        );

        // Switching to a single-provider node omits the Provider pill row cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-target-node-node-single')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('home-target-provider-row-node-single'),
          ),
          findsNothing,
        );

        // Switch back to Phone and select Alpha project.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('home-target-node-$kLocalPhoneNodeId'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-target-project-$kLocalPhoneNodeId-p-alpha',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Alpha · AGY',
        );

        // 2. Re-open Constellation and tap Claude provider pill -> updates target
        // and persists preferredAgentByNode without resetting selected project Alpha.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-target-provider-$kLocalPhoneNodeId-claude',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          rig.settingsStore.current.preferredAgentForNode(kLocalPhoneNodeId),
          'claude',
        );
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Alpha · Claude',
        );

        // 3. Open Projects overlay and pick Beta -> preserves Claude provider.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-target-manage-projects-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Beta · Claude',
        );

        // 4. Switching project back to Alpha in Target Constellation also preserves Claude.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-target-project-$kLocalPhoneNodeId-p-alpha',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Alpha · Claude',
        );

        // 5. Enter prompt and swipe right (NEW CHAT ->) -> dispatches session.create
        // with agentId: 'claude' and projectId: 'p-alpha'.
        await tester.enterText(textFieldFinder, 'Run with Claude please');
        await tester.pumpAndSettle();
        await tester.drag(omnibarFinder, const Offset(120, 0));
        await tester.pumpAndSettle();

        expect(find.byType(ChatScreen), findsOneWidget);
        final createEnv = rig.harness.sent.firstWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(createEnv.payload['agentId'], 'claude');
        expect(createEnv.payload['projectId'], 'p-alpha');
        expect(createEnv.payload['workspacePath'], '/w/alpha');
        expect(tester.takeException(), isNull);
      },
    );

    for (final brightness in const <Brightness>[
      Brightness.dark,
      Brightness.light,
    ]) {
      testWidgets(
        '360x792 narrow-viewport check (${brightness.name}): Node row + Provider capsule row + 2x2 Project grid render with zero overflow',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final rig = await _createHomeRig(
            localAgents: const <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'agy',
                name: 'Antigravity Engine',
                installed: true,
              ),
              HubRemoteAgent(
                id: 'claude',
                name: 'Claude Code PRoot',
                installed: true,
              ),
              HubRemoteAgent(
                id: 'codex',
                name: 'OpenAI Codex CLI',
                installed: true,
              ),
              HubRemoteAgent(
                id: 'gemini-cli',
                name: 'Gemini CLI Preview',
                installed: false,
              ),
            ],
            localProjects: List<HubRemoteProject>.generate(
              8,
              (i) => HubRemoteProject(
                id: 'proj-$i',
                rootPath: '/data/local/workspaces/workspace-$i',
                displayName: 'Workspace Project $i',
              ),
            ),
            extraRemoteNodes: const <HubNodeInfo>[
              HubNodeInfo(
                nodeId: 'node-pc-1',
                name: 'Shanghai Workstation',
                kind: 'desktop',
                online: true,
                agents: <HubRemoteAgent>[
                  HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
                  HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
                ],
                projects: <HubRemoteProject>[
                  HubRemoteProject(
                    id: 'pc-p1',
                    rootPath: r'C:\Users\example\Code\polyglot-mobile',
                    displayName: 'polyglot-mobile',
                  ),
                ],
              ),
              HubNodeInfo(
                nodeId: 'node-mac-2',
                name: 'MacBook Studio',
                kind: 'desktop',
                online: true,
                agents: <HubRemoteAgent>[
                  HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
                  HubRemoteAgent(id: 'codex', name: 'Codex', installed: true),
                ],
              ),
            ],
          );
          addTearDown(() => _disposeRig(rig));

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = (details) {
            errors.add(details);
            prevOnError?.call(details);
          };
          addTearDown(() => FlutterError.onError = prevOnError);

          await tester.pumpWidget(
            _wrapHomeApp(
              controller: rig.controller,
              brightness: brightness,
              textScale: 1.15,
            ),
          );
          await tester.pumpAndSettle();

          // Open HomeTargetConstellation via upward swipe.
          await tester.drag(
            find.byKey(const ValueKey<String>('home-omnibar-island')),
            const Offset(0, -95),
          );
          await tester.pumpAndSettle();

          final constellationFinder = find.byKey(
            const ValueKey<String>('home-target-constellation'),
          );
          final providerRowFinder = find.byKey(
            const ValueKey<String>(
              'home-target-provider-row-$kLocalPhoneNodeId',
            ),
          );
          final gridFinder = find.byKey(
            const ValueKey<String>('home-target-project-grid-scroll'),
          );
          expect(constellationFinder, findsOneWidget);
          expect(providerRowFinder, findsOneWidget);
          expect(gridFinder, findsOneWidget);

          // Expand progressive 2x2 fission grid to test worst-case vertical budget.
          await tester.tap(
            find.byKey(const ValueKey<String>('home-target-fission-more')),
          );
          await tester.pumpAndSettle();

          final constellationRect = tester.getRect(constellationFinder);
          final providerRowRect = tester.getRect(providerRowFinder);
          final gridRect = tester.getRect(gridFinder);
          final nodePillRect = tester.getRect(
            find.byKey(
              const ValueKey<String>('home-target-node-$kLocalPhoneNodeId'),
            ),
          );

          expect(constellationRect.left, greaterThanOrEqualTo(0.0));
          expect(
            constellationRect.right,
            lessThanOrEqualTo(kNarrowPhoneViewport.width),
          );
          expect(nodePillRect.top, greaterThanOrEqualTo(0.0));
          expect(providerRowRect.top, greaterThanOrEqualTo(nodePillRect.bottom));
          expect(gridRect.top, greaterThanOrEqualTo(providerRowRect.bottom));
          expect(
            constellationRect.bottom,
            lessThanOrEqualTo(kNarrowPhoneViewport.height),
          );

          // Uninstalled providers (e.g. gemini-cli) are filtered out completely
          // instead of rendering grey disabled pills.
          expect(
            find.byKey(
              const ValueKey<String>(
                'home-target-provider-$kLocalPhoneNodeId-gemini-cli',
              ),
            ),
            findsNothing,
          );
          expect(
            find.byKey(
              const ValueKey<String>(
                'home-target-provider-$kLocalPhoneNodeId-agy',
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey<String>(
                'home-target-provider-$kLocalPhoneNodeId-claude',
              ),
            ),
            findsOneWidget,
          );
          expect(
            rig.controller.preferredAgentForNode(kLocalPhoneNodeId),
            isNull,
          );

          expect(errors, isEmpty);
          expect(tester.binding.transientCallbackCount, 0);
        },
      );
    }

    testWidgets(
      'project selection during fallback preserves saved provider preference and restores it once reinstalled',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const projects = <HubRemoteProject>[
          HubRemoteProject(id: 'p-alpha', rootPath: '/w/alpha', displayName: 'Alpha'),
          HubRemoteProject(id: 'p-beta', rootPath: '/w/beta', displayName: 'Beta'),
        ];
        final rig = await _createHomeRig(
          initialPreferredAgentByNode: const <String, String>{
            kLocalPhoneNodeId: 'claude',
          },
          localAgents: const <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            HubRemoteAgent(id: 'claude', name: 'Claude', installed: false),
          ],
          localProjects: projects,
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final textFieldFinder = find.byKey(
          const ValueKey<String>('home-omnibar-text-field'),
        );

        // Only 1 installed agent -> falls back to AGY, no agent label bloat.
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Ask…',
        );

        // Pick Alpha from Target Constellation -> must NOT overwrite saved 'claude'.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-target-project-$kLocalPhoneNodeId-p-alpha',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.controller.preferredAgentForNode(kLocalPhoneNodeId), 'claude');
        expect(
          rig.settingsStore.current.preferredAgentForNode(kLocalPhoneNodeId),
          'claude',
        );

        // Also pick Beta from HomeProjectsOverlay -> still must NOT overwrite saved 'claude'.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-target-manage-projects-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta'));
        await tester.pumpAndSettle();
        expect(rig.controller.preferredAgentForNode(kLocalPhoneNodeId), 'claude');
        expect(
          rig.settingsStore.current.preferredAgentForNode(kLocalPhoneNodeId),
          'claude',
        );

        // Once Claude becomes installed again, live target AND HomeOmnibarTarget.resolve
        // both restore Claude automatically while keeping project Beta.
        const reinstalledNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          arch: 'aarch64',
          online: true,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
          ],
          projects: projects,
        );
        rig.controller.setNodesForTesting(const <HubNodeInfo>[reinstalledNode]);
        await tester.pumpAndSettle();

        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Beta · Claude',
        );
        final resolved = HomeOmnibarTarget.resolve(
          nodes: const <HubNodeInfo>[reinstalledNode],
          preferredAgentByNode: rig.controller.settings.preferredAgentByNode,
        );
        expect(resolved!.agentId, 'claude');
        expect(resolved.showAgentInPlaceholder, isTrue);
      },
    );

    testWidgets(
      'selecting a project when user has no saved preference keeps preferredAgentForNode null',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(
          localAgents: const <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            HubRemoteAgent(id: 'claude', name: 'Claude', installed: true),
          ],
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(id: 'p-alpha', rootPath: '/w/alpha', displayName: 'Alpha'),
            HubRemoteProject(id: 'p-beta', rootPath: '/w/beta', displayName: 'Beta'),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );

        // Pick Alpha in Target Constellation without tapping any Provider pill.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-target-project-$kLocalPhoneNodeId-p-alpha',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.controller.preferredAgentForNode(kLocalPhoneNodeId), isNull);
        expect(
          rig.settingsStore.current.preferredAgentForNode(kLocalPhoneNodeId),
          isNull,
        );

        // Pick Beta in HomeProjectsOverlay without tapping any Provider pill.
        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-target-manage-projects-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta'));
        await tester.pumpAndSettle();
        expect(rig.controller.preferredAgentForNode(kLocalPhoneNodeId), isNull);
        expect(
          rig.settingsStore.current.preferredAgentForNode(kLocalPhoneNodeId),
          isNull,
        );
      },
    );

    testWidgets(
      'single installed provider plus multiple uninstalled catalog entries omits Provider capsule row and hides agent in placeholder',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const mixedCatalogNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          arch: 'aarch64',
          online: true,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'AGY', installed: true),
            HubRemoteAgent(id: 'claude', name: 'Claude', installed: false),
            HubRemoteAgent(id: 'codex', name: 'Codex', installed: false),
            HubRemoteAgent(id: 'gemini-cli', name: 'Gemini CLI', installed: false),
          ],
          projects: <HubRemoteProject>[
            HubRemoteProject(id: 'p-alpha', rootPath: '/w/alpha', displayName: 'Alpha'),
          ],
        );

        final resolved = HomeOmnibarTarget.resolve(
          nodes: const <HubNodeInfo>[mixedCatalogNode],
        );
        expect(resolved, isNotNull);
        expect(resolved!.agentId, 'agy');
        expect(resolved.showAgentInPlaceholder, isFalse);
        expect(resolved.placeholderText, 'Phone · Ask…');

        final rig = await _createHomeRig(
          localAgents: mixedCatalogNode.agents,
          localProjects: mixedCatalogNode.projects,
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final textFieldFinder = find.byKey(
          const ValueKey<String>('home-omnibar-text-field'),
        );
        expect(
          tester.widget<TextField>(textFieldFinder).decoration?.hintText,
          'Phone · Ask…',
        );

        await tester.drag(omnibarFinder, const Offset(0, -95));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-target-provider-row-$kLocalPhoneNodeId',
            ),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
