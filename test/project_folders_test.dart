import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapWithAerospaceTheme(Widget child) => PolyglotWindowScope(
  isWindowFocused: false,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    home: child,
  ),
);

Future<PdaController> _createPairedController() async {
  final store = MemoryPdaSettingsStore(
    const PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'tok_example0001',
      deviceId: 'dev_01',
      deviceName: 'Mobile Lab',
      uiMode: PdaSettings.uiModeStudio,
    ),
  );
  final controller = PdaController(
    settingsStore: store,
    autoReconnect: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('NodesSessionsScreen unified Archipelago Studio filtering & actions', () {
    testWidgets(
      'preserves selected Studio node filter across PdaController rebuilds',
      (tester) async {
        final controller = await _createPairedController();
        addTearDown(controller.dispose);

        List<HubNodeInfo> buildNodes({required String secondTitle}) =>
            <HubNodeInfo>[
              HubNodeInfo(
                nodeId: 'node-1',
                name: 'Dev Box',
                kind: 'desktop',
                platform: 'windows',
                sessions: <HubRemoteSession>[
                  const HubRemoteSession(
                    id: 's1',
                    nodeId: 'node-1',
                    title: 'Refactor routing',
                    agentId: 'agy',
                    status: 'idle',
                    projectId: 'p1',
                    workspacePath: r'C:\Users\example\Code\demo-app',
                    entryCount: 4,
                  ),
                ],
              ),
              HubNodeInfo(
                nodeId: 'node-2',
                name: 'Cloud Sandbox',
                kind: 'cloud',
                platform: 'linux',
                sessions: <HubRemoteSession>[
                  HubRemoteSession(
                    id: 's2',
                    nodeId: 'node-2',
                    title: secondTitle,
                    agentId: 'agy',
                    status: 'idle',
                    workspacePath: '/workspace/scratch',
                    entryCount: 2,
                  ),
                ],
              ),
            ];

        controller.setNodesForTesting(
          buildNodes(secondTitle: 'Quick scratch note'),
        );

        await tester.pumpWidget(
          _wrapWithAerospaceTheme(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Refactor routing'), findsOneWidget);
        expect(find.text('Quick scratch note'), findsOneWidget);

        // Select Cloud Sandbox via Home Settings Constellation DEVICE fission.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('sky-fission-mother-hub')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('CLOUD SANDBOX'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>('sky-constellation-crown-collapse'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Refactor routing'), findsNothing);
        expect(find.text('Quick scratch note'), findsOneWidget);

        // Simulate heartbeat / inventory notification rebuilding the screen.
        controller.setNodesForTesting(
          buildNodes(secondTitle: 'Quick scratch note (updated)'),
        );
        await tester.pumpAndSettle();

        // Selected node filter persists while live session title updates.
        expect(find.text('Refactor routing'), findsNothing);
        expect(find.text('Quick scratch note (updated)'), findsOneWidget);

        // Return to ALL filter via Home Settings Constellation.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('sky-fission-mother-hub')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('home-settings-device-fission'),
            ),
            matching: find.text('ALL'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>('sky-constellation-crown-collapse'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Refactor routing'), findsOneWidget);
      },
    );

    testWidgets(
      'lists all sessions in unified Hero + temporal directory stream without folder box truncation',
      (tester) async {
        final controller = await _createPairedController();
        addTearDown(controller.dispose);

        final now = DateTime.now();
        final manySessions = List<HubRemoteSession>.generate(
          8,
          (i) => HubRemoteSession(
            id: 'sess-$i',
            nodeId: 'node-cloud',
            title: 'Task #$i',
            agentId: 'agy',
            status: 'idle',
            projectId: 'proj-main',
            workspacePath: '/home/example/acme-app',
            entryCount: i + 1,
            updatedAt: now.subtract(Duration(minutes: i * 10)),
          ),
        );

        final node = HubNodeInfo(
          nodeId: 'node-cloud',
          name: 'Cloud Sandbox',
          kind: 'cloud',
          platform: 'linux',
          sessions: manySessions,
        );
        controller.setNodesForTesting(<HubNodeInfo>[node]);

        await tester.pumpWidget(
          _wrapWithAerospaceTheme(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Task #0'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -350));
        await tester.pumpAndSettle();
        expect(find.text('Task #7'), findsOneWidget);
      },
    );

    testWidgets(
      'Home Omnibar swipe-up blooms Target Constellation bound to node projects and retires CreateSessionSheet',
      (tester) async {
        final controller = await _createPairedController();
        addTearDown(controller.dispose);

        const node = HubNodeInfo(
          nodeId: 'node-1',
          name: 'Lab Desktop',
          kind: 'desktop',
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'Antigravity', installed: true),
          ],
          projects: <HubRemoteProject>[
            HubRemoteProject(
              id: 'p-alpha',
              rootPath: '/home/example/alpha',
              displayName: 'Alpha',
            ),
            HubRemoteProject(
              id: 'p-beta',
              rootPath: '/home/example/beta',
              displayName: 'Beta',
            ),
          ],
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 's-alpha',
              nodeId: 'node-1',
              title: 'Alpha task',
              agentId: 'agy',
              status: 'idle',
              projectId: 'p-alpha',
              workspacePath: '/home/example/alpha',
            ),
            HubRemoteSession(
              id: 's-beta',
              nodeId: 'node-1',
              title: 'Beta task',
              agentId: 'agy',
              status: 'idle',
              projectId: 'p-beta',
              workspacePath: '/home/example/beta',
            ),
          ],
        );
        controller.setNodesForTesting(<HubNodeInfo>[node]);

        await tester.pumpWidget(
          _wrapWithAerospaceTheme(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        // Legacy + compose orb & CreateSessionSheet are retired cleanly.
        expect(
          find.byKey(const ValueKey<String>('home-new-chat-button')),
          findsNothing,
        );

        // Swipe up on Home Omnibar blooms Target Constellation with Lab Desktop projects.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(0, -90),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );
        expect(find.text('Lab Desktop'), findsOneWidget);
        expect(find.text('General'), findsOneWidget);
        expect(find.text('Alpha'), findsOneWidget);
        expect(find.text('Beta'), findsOneWidget);

        await tester.tap(find.text('Beta'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsNothing,
        );
        expect(find.text('Beta task'), findsOneWidget);
      },
    );
  });
}
