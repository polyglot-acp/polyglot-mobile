import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat/chat_session_host_scope.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_jump_breadcrumb.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_session_portal.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';

Widget _wrapNarrowChatApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = true,
}) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(
      brightness: brightness,
      accentId: 'supernova',
    ).copyWith(platform: TargetPlatform.android),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: kNarrowPhoneViewport,
        padding: const EdgeInsets.only(top: 44, bottom: 24),
        viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        disableAnimations: disableAnimations,
      ),
      child: child!,
    ),
    home: home,
  ),
);

void main() {
  group('ChatSessionHostScope portal jump & return-stack restoration', () {
    testWidgets(
      'standalone ChatSessionHostScope decouples portal resolution, route creation, and origin restoration without ChatScreen ancestor',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceId: 'dev_example_01',
              deviceName: 'Test Phone',
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));
        final returnStack = KnowledgeJumpReturnStack();
        addTearDown(() {
          returnStack.dispose();
          controller.dispose();
        });

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-origin',
                nodeId: kLocalPhoneNodeId,
                title: 'Origin Host',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-dest',
                nodeId: kLocalPhoneNodeId,
                title: 'Destination Host',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);

        String? builtDestNode;
        String? builtDestSession;
        double? restoredOffset;
        String? restoredEntryId;
        PdaController? resolvedController;

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatSessionHostScope(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-origin',
              jumpReturnStack: returnStack,
              readJumpContext: () => (
                returnStack: returnStack,
                scrollOffset: 164.0,
              ),
              restoreJumpOrigin: ({scrollOffset, entryId}) {
                restoredOffset = scrollOffset;
                restoredEntryId = entryId;
              },
              buildSessionRoute: ({
                required controller,
                required nodeId,
                required sessionId,
                jumpReturnStack,
              }) {
                builtDestNode = nodeId;
                builtDestSession = sessionId;
                return MaterialPageRoute<void>(
                  builder: (routeContext) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        key: const ValueKey<String>('dest-back-button'),
                        onPressed: () => Navigator.of(routeContext).pop(),
                        child: Text('Routed:$sessionId'),
                      ),
                    ),
                  ),
                );
              },
              child: Scaffold(
                body: Builder(
                  builder: (hostContext) {
                    resolvedController = resolveHostChatController(hostContext);
                    return ElevatedButton(
                      key: const ValueKey<String>('host-portal-trigger'),
                      onPressed: () {
                        openMobileSessionPortal(
                          hostContext,
                          target: const PolyglotSessionPortalTarget(
                            sessionId: 'sess-dest',
                          ),
                          sourceScrollOffset: 164.0,
                          sourceEntryId: 'entry-origin-42',
                        );
                      },
                      child: const Text('Jump'),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(identical(resolvedController, controller), isTrue);

        await tester.tap(
          find.byKey(const ValueKey<String>('host-portal-trigger')),
        );
        await tester.pumpAndSettle();

        expect(builtDestNode, kLocalPhoneNodeId);
        expect(builtDestSession, 'sess-dest');
        expect(find.text('Routed:sess-dest'), findsOneWidget);
        expect(returnStack.length, 1);
        expect(returnStack.peek?.sessionId, 'sess-origin');
        expect(returnStack.peek?.scrollOffset, closeTo(164.0, 0.01));
        expect(returnStack.peek?.entryId, 'entry-origin-42');

        // Pop destination route -> unwinds return stack and restores origin.
        await tester.tap(find.byKey(const ValueKey<String>('dest-back-button')));
        await tester.pumpAndSettle();

        expect(returnStack.isEmpty, isTrue);
        expect(restoredOffset, closeTo(164.0, 0.01));
        expect(restoredEntryId, 'entry-origin-42');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ChatScreen wires ChatSessionHostScope end-to-end so returning from portal actively restores displaced scroll offset',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceId: 'dev_example_01',
              deviceName: 'Test Phone',
              uiMode: PdaSettings.uiModeStudio,
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));
        addTearDown(controller.dispose);

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-alpha',
                nodeId: kLocalPhoneNodeId,
                title: 'Alpha Thread',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-beta',
                nodeId: kLocalPhoneNodeId,
                title: 'Beta Thread',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-alpha',
            seq: 24,
            title: 'Alpha Thread',
            entries: <Map<String, Object?>>[
              for (var i = 0; i < 24; i++)
                wireAssistantEntry(
                  id: 'alpha-msg-$i',
                  text: 'Alpha scrollable paragraph #$i for scroll restoration.',
                ),
            ],
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-beta',
            seq: 1,
            title: 'Beta Thread',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'beta-msg-1', text: 'Arrived in Beta.'),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-alpha',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final alphaScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        alphaScrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle();
        final savedOffset = alphaScrollable.position.pixels;
        expect(savedOffset, closeTo(120.0, 1.0));

        // Verify ChatSessionHostScope is present inside ChatScreen subtree and
        // reports the live scroll offset before jumping.
        final hostContext = tester.element(find.byType(ListView));
        final hostScope = ChatSessionHostScope.maybeOf(hostContext);
        expect(hostScope, isNotNull);
        expect(hostScope!.readJumpContext()?.scrollOffset, closeTo(120.0, 1.0));

        final opened = openMobileSessionPortal(
          hostContext,
          target: const PolyglotSessionPortalTarget(sessionId: 'sess-beta'),
          sourceScrollOffset: savedOffset,
        );
        expect(opened, isTrue);
        await tester.pumpAndSettle();

        expect(find.text('Arrived in Beta.'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsOneWidget);

        // Displace Alpha's underlying scroll offset away from 120.0 while Beta
        // is on top of the navigator stack so the return assertion proves
        // restoreJumpOrigin actively restores savedOffset rather than passing
        // vacuously on an untouched ScrollPosition.
        alphaScrollable.position.jumpTo(0.0);
        await tester.pump();
        expect(alphaScrollable.position.pixels, closeTo(0.0, 1.0));

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
        expect(alphaScrollable.position.pixels, closeTo(savedOffset, 1.0));
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
