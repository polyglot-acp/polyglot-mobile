import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/project_folder_groups.dart';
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
  group('groupNodeSessionsIntoFolders', () {
    test(
      'groups explicit projects, Windows/POSIX workspacePath fallbacks, and scratch_workspace into General',
      () {
        final node = HubNodeInfo(
          nodeId: 'node-dev-1',
          name: 'Workstation',
          kind: 'desktop',
          platform: 'windows',
          projects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'proj-alpha',
              rootPath: r'C:\Users\example\Code\alpha-app',
              displayName: 'Alpha App',
              pinned: true,
              workspaces: <HubRemoteWorktree>[
                HubRemoteWorktree(
                  path: r'C:\Users\example\Code\alpha-app-wt-feat',
                  kind: 'linked',
                  displayLabel: 'feat/folders',
                  branch: 'feat/folders',
                ),
              ],
            ),
            HubRemoteProject(
              id: 'proj-empty',
              rootPath: '/srv/example/empty-repo',
              displayName: 'Empty Repo',
            ),
          ],
          sessions: const <HubRemoteSession>[
            // Matches explicit project via projectId.
            HubRemoteSession(
              id: 's-proj-id',
              nodeId: 'node-dev-1',
              title: 'Alpha by projectId',
              agentId: 'agy',
              status: 'idle',
              projectId: 'proj-alpha',
              workspacePath: r'C:\Users\example\Code\alpha-app',
            ),
            // Matches explicit project via normalized Windows path + worktree.
            HubRemoteSession(
              id: 's-proj-wt',
              nodeId: 'node-dev-1',
              title: 'Alpha by worktree path',
              agentId: 'codex',
              status: 'running',
              workspacePath: r'c:/users/example/code/alpha-app-wt-feat/',
              worktreeBranch: 'feat/folders',
            ),
            // Matches explicit project via subdirectory prefix.
            HubRemoteSession(
              id: 's-proj-sub',
              nodeId: 'node-dev-1',
              title: 'Alpha nested subdir',
              agentId: 'agy',
              status: 'idle',
              workspacePath: r'C:\Users\example\Code\alpha-app\packages\core',
            ),
            // Derived Windows workspace folder (merged despite slash/case diff).
            HubRemoteSession(
              id: 's-win-1',
              nodeId: 'node-dev-1',
              title: 'Win derived 1',
              agentId: 'agy',
              status: 'idle',
              workspacePath: r'C:\Users\example\Repos\win-tool',
            ),
            HubRemoteSession(
              id: 's-win-2',
              nodeId: 'node-dev-1',
              title: 'Win derived 2',
              agentId: 'agy',
              status: 'idle',
              workspacePath: 'c:/users/example/repos/win-tool/',
            ),
            // Derived POSIX workspace folder.
            HubRemoteSession(
              id: 's-posix-1',
              nodeId: 'node-dev-1',
              title: 'Posix derived',
              agentId: 'claude',
              status: 'idle',
              workspacePath: '/home/example/code/cloud-worker/',
            ),
            // Scratch workspace (Windows) -> General.
            HubRemoteSession(
              id: 's-scratch-win',
              nodeId: 'node-dev-1',
              title: 'Windows scratch chat',
              agentId: 'agy',
              status: 'idle',
              workspacePath:
                  r'C:\Users\example\AppData\Roaming\Polyglot\scratch_workspace',
            ),
            // Scratch workspace (POSIX) + empty workspace -> General.
            HubRemoteSession(
              id: 's-scratch-posix',
              nodeId: 'node-dev-1',
              title: 'POSIX scratch chat',
              agentId: 'agy',
              status: 'idle',
              workspacePath: '/home/example/.polyglot/scratch_workspace',
            ),
            HubRemoteSession(
              id: 's-unassigned',
              nodeId: 'node-dev-1',
              title: 'Unassigned chat',
              agentId: 'agy',
              status: 'idle',
            ),
          ],
        );

        final folders = groupNodeSessionsIntoFolders(node);
        expect(
          folders.map((f) => f.displayName).toList(),
          <String>[
            'Alpha App',
            'win-tool',
            'cloud-worker',
            'Empty Repo',
            'General',
          ],
        );

        final alpha = folders[0];
        expect(alpha.id, 'proj:proj-alpha');
        expect(alpha.hasRunning, isTrue);
        expect(alpha.sessions.map((s) => s.id).toList(), <String>[
          's-proj-wt', // running floats first
          's-proj-id',
          's-proj-sub',
        ]);

        final winTool = folders[1];
        expect(winTool.project, isNull);
        expect(winTool.sessions.map((s) => s.id).toList(), <String>[
          's-win-1',
          's-win-2',
        ]);

        final cloudWorker = folders[2];
        expect(cloudWorker.sessions.map((s) => s.id).toList(), <String>[
          's-posix-1',
        ]);

        final emptyRepo = folders[3];
        expect(emptyRepo.sessions, isEmpty);

        final general = folders[4];
        expect(general.isGeneral, isTrue);
        expect(general.id, kGeneralFolderId);
        expect(general.sessions.map((s) => s.id).toList(), <String>[
          's-scratch-win',
          's-scratch-posix',
          's-unassigned',
        ]);
      },
    );

    test('prioritizes folders with pending approvals above running and idle', () {
      const node = HubNodeInfo(
        nodeId: 'node-1',
        name: 'Cloud Node',
        kind: 'cloud',
        sessions: <HubRemoteSession>[
          HubRemoteSession(
            id: 's-run',
            nodeId: 'node-1',
            title: 'Running job',
            agentId: 'agy',
            status: 'running',
            workspacePath: '/workspace/beta',
          ),
          HubRemoteSession(
            id: 's-appr',
            nodeId: 'node-1',
            title: 'Waiting approval',
            agentId: 'agy',
            status: 'needsPermission',
            hasPendingPermission: true,
            workspacePath: '/workspace/zeta',
          ),
        ],
      );

      final folders = groupNodeSessionsIntoFolders(node);
      expect(folders.map((f) => f.displayName).toList(), <String>[
        'zeta',
        'beta',
      ]);
      expect(folders.first.hasPendingAction, isTrue);
    });

    test('formats compact relative timestamps deterministically', () {
      final now = DateTime.utc(2026, 12, 20, 15, 0);
      expect(formatCompactRelativeTime(null, now: now), '');
      expect(
        formatCompactRelativeTime(
          DateTime.utc(2026, 12, 20, 14, 59, 40),
          now: now,
        ),
        'now',
      );
      expect(
        formatCompactRelativeTime(DateTime.utc(2026, 12, 20, 14, 48), now: now),
        '12m',
      );
      expect(
        formatCompactRelativeTime(DateTime.utc(2026, 12, 20, 11, 0), now: now),
        '4h',
      );
      expect(
        formatCompactRelativeTime(DateTime.utc(2026, 12, 18, 15, 0), now: now),
        '2d',
      );
    });
  });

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

        // Select Cloud Sandbox filter chip.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-filter-node-node-2')),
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

        // Return to All filter chip.
        await tester.tap(find.byKey(const ValueKey<String>('home-filter-all')));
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
      'floating + compose orb opens CreateSessionSheet bound to selected node',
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

        await tester.tap(
          find.byKey(const ValueKey<String>('home-new-chat-button')),
        );
        await tester.pumpAndSettle();

        expect(find.text('New Session on Lab Desktop'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('create-session-workspace-field')),
          findsOneWidget,
        );

        Navigator.of(tester.element(find.text('New Session on Lab Desktop')))
            .pop();
        await tester.pumpAndSettle();
        expect(find.text('Beta task'), findsOneWidget);
      },
    );
  });
}
