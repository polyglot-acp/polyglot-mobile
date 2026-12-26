import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/home/home_omnibar_solver.dart';
import 'package:polyglot_mobile/ui/home/home_session_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Baton 2 Pillar 1 — Home Omnibar Solver & Models SoT', () {
    test('HomeOmnibarCompassSolver locks ← search, → send/exit, ↑ target cleanly', () {
      // Sub-threshold movement remains undecided.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(8, 0),
          isSearchMode: false,
          allowRightSend: true,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.none,
      );

      // Left swipe in Omnibar locks inline Search morph.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(-28, 3),
          isSearchMode: false,
          allowRightSend: true,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.leftSearch,
      );

      // Right swipe in Omnibar locks Send when content exists, else none.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(32, -2),
          isSearchMode: false,
          allowRightSend: true,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.rightSend,
      );
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(32, -2),
          isSearchMode: false,
          allowRightSend: false,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.none,
      );

      // Right swipe in Search mode exits back to Omnibar.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(32, 0),
          isSearchMode: true,
          allowRightSend: false,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.rightExitSearch,
      );

      // Upward swipe in Omnibar blooms Target Constellation.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(2, -28),
          isSearchMode: false,
          allowRightSend: true,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.upTarget,
      );

      // Upward swipe suppressed while in Search mode.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(2, -28),
          isSearchMode: true,
          allowRightSend: false,
          allowLeftSearch: true,
          allowUpTarget: true,
        ),
        HomeOmnibarAxis.none,
      );

      // Downward swipe closes Target Constellation when open in Omnibar mode.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(2, 28),
          isSearchMode: false,
          allowRightSend: false,
          allowLeftSearch: true,
          allowUpTarget: false,
          allowDownCloseTarget: true,
        ),
        HomeOmnibarAxis.downCloseTarget,
      );

      // Downward swipe exits Search mode when enabled.
      expect(
        HomeOmnibarCompassSolver.resolveDirection(
          const Offset(2, 28),
          isSearchMode: true,
          allowRightSend: false,
          allowLeftSearch: false,
          allowUpTarget: false,
          allowDownExitSearch: true,
        ),
        HomeOmnibarAxis.downExitSearch,
      );
    });

    test('HomeOmnibarCompassSolver evaluates rubber-banded progress curves', () {
      final sendPose = HomeOmnibarCompassSolver.evaluateRightSend(rawDx: 64);
      expect(sendPose.axis, HomeOmnibarAxis.rightSend);
      expect(sendPose.sendProgress, 1.0);
      expect(sendPose.translateX, greaterThan(0));

      final searchPose = HomeOmnibarCompassSolver.evaluateLeftSearch(rawDx: -52);
      expect(searchPose.axis, HomeOmnibarAxis.leftSearch);
      expect(searchPose.searchProgress, 1.0);
      expect(searchPose.translateX, lessThan(0));

      final exitSearchPose = HomeOmnibarCompassSolver.evaluateRightExitSearch(
        rawDx: 52,
      );
      expect(exitSearchPose.axis, HomeOmnibarAxis.rightExitSearch);
      expect(exitSearchPose.searchProgress, 1.0);
      expect(exitSearchPose.translateX, greaterThan(0));

      final downExitSearchPose =
          HomeOmnibarCompassSolver.evaluateDownExitSearch(rawDy: 52);
      expect(downExitSearchPose.axis, HomeOmnibarAxis.downExitSearch);
      expect(downExitSearchPose.searchProgress, 1.0);
      expect(downExitSearchPose.translateY, greaterThan(0));

      final targetPose = HomeOmnibarCompassSolver.evaluateUpTarget(rawDy: -44);
      expect(targetPose.axis, HomeOmnibarAxis.upTarget);
      expect(targetPose.targetProgress, 1.0);
      expect(targetPose.translateY, lessThan(0));

      final closeTargetPose = HomeOmnibarCompassSolver.evaluateDownCloseTarget(
        rawDy: 44,
      );
      expect(closeTargetPose.axis, HomeOmnibarAxis.downCloseTarget);
      expect(closeTargetPose.targetProgress, 1.0);
      expect(closeTargetPose.translateY, greaterThan(0));
    });

    test('HomeOmnibarCompassSolver.canStartUpwardTarget protects multiline text scroll while preserving rim bloom', () {
      // Single-line / non-overflowing draft allows upward swipe anywhere.
      expect(
        HomeOmnibarCompassSolver.canStartUpwardTarget(
          textScrollOffset: 0.0,
          maxScrollExtent: 0.0,
          startedOnRim: false,
        ),
        isTrue,
      );
      // Overflowing multiline draft blocks inner upward drag so TextField scrolls.
      expect(
        HomeOmnibarCompassSolver.canStartUpwardTarget(
          textScrollOffset: 0.0,
          maxScrollExtent: 48.0,
          startedOnRim: false,
        ),
        isFalse,
      );
      expect(
        HomeOmnibarCompassSolver.canStartUpwardTarget(
          textScrollOffset: 24.0,
          maxScrollExtent: 48.0,
          startedOnRim: false,
        ),
        isFalse,
      );
      // Outer rim drag still blooms Target Constellation even with multiline overflow.
      expect(
        HomeOmnibarCompassSolver.canStartUpwardTarget(
          textScrollOffset: 24.0,
          maxScrollExtent: 48.0,
          startedOnRim: true,
        ),
        isTrue,
      );
    });

    test('HomeSessionItem.isAliveIsland elevates ONLY Running / Needs-Approval / Pinned', () {
      const node = HubNodeInfo(
        nodeId: 'node-pc',
        name: 'PC',
        kind: 'desktop',
        online: true,
      );
      const baseSession = HubRemoteSession(
        id: 's1',
        nodeId: 'node-pc',
        title: 'Task',
        agentId: 'codex',
        status: 'idle',
      );
      HomeSessionItem buildItem({
        bool isPinned = false,
        bool isActive = false,
        bool needsApproval = false,
        bool isError = false,
      }) => HomeSessionItem(
        node: node,
        session: baseSession,
        title: 'Task',
        updatedAt: DateTime.utc(2026, 12, 26, 10, 0),
        isLocal: false,
        isPinned: isPinned,
        isActive: isActive,
        needsApproval: needsApproval,
        isError: isError,
      );

      expect(buildItem().isAliveIsland, isFalse);
      expect(buildItem(isError: true).isAliveIsland, isFalse);
      expect(buildItem(isActive: true).isAliveIsland, isTrue);
      expect(buildItem(needsApproval: true).isAliveIsland, isTrue);
      expect(buildItem(isPinned: true).isAliveIsland, isTrue);
    });

    test('HomeOmnibarTarget resolves node/project anchor and degrades cleanly when removed', () {
      const phoneNode = HubNodeInfo(
        nodeId: kLocalPhoneNodeId,
        name: kLocalPhoneNodeName,
        kind: 'local',
        online: true,
        agents: <HubRemoteAgent>[HubRemoteAgent(id: 'agy', name: 'Local')],
      );
      const pcNode = HubNodeInfo(
        nodeId: 'node-pc',
        name: 'PC',
        kind: 'desktop',
        online: true,
        projects: <HubRemoteProject>[
          HubRemoteProject(
            id: 'proj-1',
            rootPath: '/workspace/polyglot-mobile',
            displayName: 'polyglot-mobile',
          ),
        ],
      );

      final defaultTarget = HomeOmnibarTarget.resolve(
        nodes: const <HubNodeInfo>[phoneNode, pcNode],
      );
      expect(defaultTarget, isNotNull);
      expect(defaultTarget!.nodeId, kLocalPhoneNodeId);
      expect(defaultTarget.placeholderText, 'Phone · Ask…');

      const pinnedProject = HomeOmnibarTarget(
        nodeId: 'node-pc',
        nodeName: 'PC',
        isLocal: false,
        projectId: 'proj-1',
        projectName: 'polyglot-mobile',
        workspacePath: '/workspace/polyglot-mobile',
      );
      final resolvedProject = HomeOmnibarTarget.resolve(
        nodes: const <HubNodeInfo>[phoneNode, pcNode],
        selected: pinnedProject,
      );
      expect(resolvedProject!.projectId, 'proj-1');
      expect(resolvedProject.placeholderText, 'PC · polyglot-mobile · Ask…');

      // If the project disappears on refresh, degrades cleanly to PC · General.
      final withoutProject = pcNode.copyWith(projects: const <HubRemoteProject>[]);
      final degraded = HomeOmnibarTarget.resolve(
        nodes: <HubNodeInfo>[phoneNode, withoutProject],
        selected: pinnedProject,
      );
      expect(degraded!.nodeId, 'node-pc');
      expect(degraded.isGeneral, isTrue);
      expect(degraded.placeholderText, 'PC · Ask…');
    });

    test('WorkspaceCardItem.fromHomeSession formats clean @session:<id> quote & parses cleanly', () {
      final card = WorkspaceCardItem.fromHomeSession(
        nodeId: 'node-pc',
        nodeName: 'PC',
        sessionId: 'sess-42',
        title: 'Refactor Composer',
        excerpt: 'Finished translucent chrome pass.',
      );
      expect(card.kind, WorkspaceCardKind.session);
      expect(card.isSessionReference, isTrue);
      expect(card.sessionReferenceToken, '@session:sess-42');

      final snippet = SingularityWorkspaceController.formatCardsForQuote(
        <WorkspaceCardItem>[card],
      );
      expect(snippet, contains('[@session:sess-42 · Refactor Composer · PC]'));
      expect(snippet, contains('Finished translucent chrome pass.'));

      final segments = parseQuotedSnippetSegments(snippet);
      expect(segments, hasLength(1));
      expect(segments.first.source, contains('@session:sess-42'));
      expect(segments.first.body, contains('Finished translucent chrome pass.'));

      final formattedPrompt = formatPromptWithQuote('Continue this work', snippet);
      expect(formattedPrompt, contains('@session:sess-42'));
      expect(formattedPrompt, endsWith('Continue this work'));

      // Long session titles stay truncated (< 120 chars) so quoted_prompt_parser always parses cleanly,
      // and HomeSessionItem.toSessionReferenceCard forwards workspaceLabel & updatedAt.
      const node = HubNodeInfo(
        nodeId: 'node-pc',
        name: 'Workstation',
        kind: 'desktop',
        online: true,
      );
      final longTitle = List<String>.filled(25, 'Architecture').join(' ');
      final item = HomeSessionItem(
        node: node,
        session: const HubRemoteSession(
          id: 'sess-long',
          nodeId: 'node-pc',
          title: 'Long',
          agentId: 'codex',
          status: 'idle',
        ),
        title: longTitle,
        updatedAt: DateTime.utc(2026, 12, 26, 10, 30),
        isLocal: false,
        isPinned: false,
        isActive: false,
        needsApproval: false,
        isError: false,
        excerpt: 'Summary excerpt',
        workspaceLabel: 'polyglot-mobile',
      );
      final longCard = item.toSessionReferenceCard();
      expect(longCard.preview, contains('polyglot-mobile'));
      expect(longCard.timestamp, isNotEmpty);
      final longSnippet = SingularityWorkspaceController.formatCardsForQuote(
        <WorkspaceCardItem>[longCard],
      );
      final longHeaderEnd = longSnippet.indexOf(']');
      expect(longHeaderEnd, greaterThan(0));
      expect(longHeaderEnd, lessThan(120));
      final longSegments = parseQuotedSnippetSegments(longSnippet);
      expect(longSegments, hasLength(1));
      expect(longSegments.first.source, contains('@session:sess-long'));
    });

    test('PdaControllerProjects enforces local add-only fail-closed & remote CRUD', () async {
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(const PdaSettings()),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);

      controller.setNodesForTesting(const <HubNodeInfo>[
        HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          projects: <HubRemoteProject>[
            HubRemoteProject(
              id: 'local-p1',
              rootPath: '/data/local/workspaces/notes',
              displayName: 'Notes',
            ),
          ],
        ),
        HubNodeInfo(
          nodeId: 'node-pc',
          name: 'Workstation',
          kind: 'desktop',
          online: true,
          projects: <HubRemoteProject>[
            HubRemoteProject(
              id: 'pc-p1',
              rootPath: '/home/dev/demo',
              displayName: 'Demo',
            ),
          ],
        ),
      ]);

      // Capability boundaries: local phone is add-only, desktop supports rename/remove.
      expect(controller.canAddProject(kLocalPhoneNodeId), isTrue);
      expect(controller.supportsProjectRenameOrRemove(kLocalPhoneNodeId), isFalse);
      expect(controller.canAddProject('node-pc'), isTrue);
      expect(controller.supportsProjectRenameOrRemove('node-pc'), isTrue);

      // Local rename & remove fail closed with UnsupportedError.
      await expectLater(
        () => controller.renameProject(
          nodeId: kLocalPhoneNodeId,
          projectId: 'local-p1',
          name: 'Renamed',
        ),
        throwsUnsupportedError,
      );
      await expectLater(
        () => controller.removeProject(
          nodeId: kLocalPhoneNodeId,
          projectId: 'local-p1',
        ),
        throwsUnsupportedError,
      );

      // Local add succeeds.
      await controller.addProjectForNode(
        nodeId: kLocalPhoneNodeId,
        rootPath: '/data/local/workspaces/scratch',
        name: 'Scratch',
      );
      expect(
        controller.nodeById(kLocalPhoneNodeId)!.projects.map((p) => p.displayName),
        contains('Scratch'),
      );

      // Remote add, rename, remove all mutate cleanly.
      await controller.addProjectForNode(
        nodeId: 'node-pc',
        rootPath: '/home/dev/app',
        name: 'App',
      );
      expect(
        controller.nodeById('node-pc')!.projects.map((p) => p.displayName),
        contains('App'),
      );

      await controller.renameProject(
        nodeId: 'node-pc',
        projectId: 'pc-p1',
        name: 'Demo Renamed',
      );
      expect(
        controller.nodeById('node-pc')!.projects.first.displayName,
        'Demo Renamed',
      );

      await controller.removeProject(
        nodeId: 'node-pc',
        projectId: 'pc-p1',
      );
      expect(
        controller.nodeById('node-pc')!.projects.any((p) => p.id == 'pc-p1'),
        isFalse,
      );
    });
  });
}
