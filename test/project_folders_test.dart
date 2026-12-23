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
      homeMode: PdaSettings.uiModeStudio,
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

  group('NodesSessionsScreen project folders & pagination', () {
    testWidgets(
      'collapses/expands folders and preserves UI state across PdaController rebuilds',
      (tester) async {
        final controller = await _createPairedController();
        addTearDown(controller.dispose);

        HubNodeInfo buildNode({required String secondTitle}) => HubNodeInfo(
          nodeId: 'node-1',
          name: 'Dev Box',
          kind: 'desktop',
          platform: 'windows',
          projects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'p1',
              rootPath: r'C:\Users\example\Code\demo-app',
              displayName: 'demo-app',
            ),
          ],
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
            HubRemoteSession(
              id: 's2',
              nodeId: 'node-1',
              title: secondTitle,
              agentId: 'agy',
              status: 'idle',
              workspacePath:
                  r'C:\Users\example\AppData\Roaming\Polyglot\scratch_workspace',
              entryCount: 2,
            ),
          ],
        );

        controller.setNodesForTesting(<HubNodeInfo>[
          buildNode(secondTitle: 'Quick scratch note'),
        ]);

        await tester.pumpWidget(
          _wrapWithAerospaceTheme(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('demo-app'), findsOneWidget);
        expect(find.text('General'), findsOneWidget);
        expect(find.text('Refactor routing'), findsOneWidget);
        expect(find.text('Quick scratch note'), findsOneWidget);

        // Collapse demo-app folder.
        final demoHeader = find.byKey(
          const ValueKey<String>('folder-header-node-1-proj:p1'),
        );
        await tester.tap(demoHeader);
        await tester.pumpAndSettle();

        expect(find.text('Refactor routing'), findsNothing);
        expect(find.text('Quick scratch note'), findsOneWidget);

        // Simulate heartbeat / inventory notification rebuilding the screen.
        controller.setNodesForTesting(<HubNodeInfo>[
          buildNode(secondTitle: 'Quick scratch note (updated)'),
        ]);
        await tester.pumpAndSettle();

        // Collapsed state is preserved while General updates live.
        expect(find.text('Refactor routing'), findsNothing);
        expect(find.text('Quick scratch note (updated)'), findsOneWidget);

        // Expand demo-app back.
        await tester.tap(demoHeader);
        await tester.pumpAndSettle();
        expect(find.text('Refactor routing'), findsOneWidget);
      },
    );

    testWidgets(
      'paginates sessions per folder with Show N more and Show less',
      (tester) async {
        final controller = await _createPairedController();
        addTearDown(controller.dispose);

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
          ),
        );

        final node = HubNodeInfo(
          nodeId: 'node-cloud',
          name: 'Cloud Sandbox',
          kind: 'cloud',
          platform: 'linux',
          projects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'proj-main',
              rootPath: '/home/example/acme-app',
              displayName: 'acme-app',
            ),
          ],
          sessions: manySessions,
        );
        controller.setNodesForTesting(<HubNodeInfo>[node]);

        await tester.pumpWidget(
          _wrapWithAerospaceTheme(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        // Initial cap shows first 5 sessions and hides remaining 3.
        for (var i = 0; i < 5; i++) {
          expect(find.text('Task #$i'), findsOneWidget);
        }
        expect(find.text('Task #5'), findsNothing);
        expect(find.text('Show 3 more'), findsOneWidget);

        // Tap Show 3 more -> all 8 sessions become visible + Show less appears.
        final showMoreFinder = find.byKey(
          const ValueKey<String>('folder-more-node-cloud-proj:proj-main'),
        );
        await tester.ensureVisible(showMoreFinder);
        await tester.pumpAndSettle();
        await tester.tap(showMoreFinder);
        await tester.pumpAndSettle();

        for (var i = 0; i < 8; i++) {
          expect(find.text('Task #$i'), findsOneWidget);
        }
        expect(find.text('Show 3 more'), findsNothing);
        expect(find.text('Show less'), findsOneWidget);

        // Pagination state persists across controller rebuild notifications.
        controller.setNodesForTesting(<HubNodeInfo>[node]);
        await tester.pumpAndSettle();
        expect(find.text('Task #7'), findsOneWidget);

        // Scroll down so Show less is within the 800x600 test viewport, then tap.
        final showLessFinder = find.byKey(
          const ValueKey<String>('folder-less-node-cloud-proj:proj-main'),
        );
        await tester.drag(find.byType(ListView), const Offset(0, -300));
        await tester.pumpAndSettle();
        await tester.tap(showLessFinder);
        await tester.pumpAndSettle();

        expect(find.text('Task #5'), findsNothing);
        expect(find.text('Show 3 more'), findsOneWidget);
      },
    );

    testWidgets(
      'folder + button pre-binds CreateSessionSheet to that project without toggling folder',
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

        // Tap + on Beta (the second project).
        final betaAdd = find.byKey(
          const ValueKey<String>('folder-add-node-1-proj:p-beta'),
        );
        await tester.tap(betaAdd);
        await tester.pumpAndSettle();

        expect(find.text('New Session on Lab Desktop'), findsOneWidget);
        final workspaceField = tester.widget<DropdownButtonFormField<String>>(
          find.byKey(const ValueKey<String>('create-session-workspace-field')),
        );
        expect(workspaceField.initialValue, 'proj:p-beta');

        // Dismiss sheet and verify Beta folder remained expanded.
        Navigator.of(tester.element(find.text('New Session on Lab Desktop')))
            .pop();
        await tester.pumpAndSettle();
        expect(find.text('Beta task'), findsOneWidget);
      },
    );
  });
}
