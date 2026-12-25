
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/widgets/archipelago_home_widgets.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  final base = buildPolyglotTheme(
    brightness: brightness,
    accentId: 'supernova',
  );
  final surface = PolyglotSurfaceTheme.resolve(
    isRoomMode: true,
    roomStyle: brightness == Brightness.light
        ? RoomStyle.editorialLight
        : RoomStyle.editorialNight,
    colors: base.extension<PolyglotColors>()!,
  );
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: base.copyWith(
        extensions: <ThemeExtension<dynamic>>[
          base.extension<PolyglotColors>()!,
          surface,
        ],
      ),
      home: disableAnimations
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: child,
            )
          : child,
    ),
  );
}

void main() {
  group('Wave 3C-D: Live-QA Micro-Fixes (MCP Tool prefix & Studio subtitle)', () {
    HubRemoteTranscriptEntry mcpTool({
      required String id,
      required String title,
      String kind = 'execute',
      String status = 'in_progress',
    }) {
      return HubRemoteTranscriptEntry(
        id: id,
        type: 'tool_call',
        kind: kind,
        title: title,
        status: status,
        timestamp: DateTime.utc(2026, 12, 24, 10, 0),
      );
    }

    test(
      'RoomActionWhitelist strips space-separated "MCP Tool <name>" prefixes accurately',
      () {
        final screenshot = mcpTool(
          id: 'tc-1',
          title: 'MCP Tool pu_screenshot',
        );
        final swipe = mcpTool(
          id: 'tc-2',
          title: 'MCP Tool pu_swipe',
        );
        final click = mcpTool(
          id: 'tc-3',
          title: 'MCP Tool pu_click',
        );
        final setUiMode = mcpTool(
          id: 'tc-4',
          title: 'MCP Tool polyglot_set_ui_mode',
          status: 'completed',
        );
        final setCot = mcpTool(
          id: 'tc-5',
          title: 'MCP Tool polyglot_set_cot_visibility',
          status: 'completed',
        );
        final colonTool = mcpTool(
          id: 'tc-6',
          title: 'Tool: pu_screenshot',
        );

        // Observation-only device tool -> "Viewing screen…".
        expect(
          RoomActionWhitelist.classify(screenshot),
          RoomActionCategory.device,
        );
        expect(
          RoomActionWhitelist.classify(colonTool),
          RoomActionCategory.device,
        );
        final viewSummary = RoomActionWhitelist.summarizeGroup(
          <HubRemoteTranscriptEntry>[screenshot],
        );
        expect(viewSummary.category, RoomActionCategory.device);
        expect(viewSummary.label, 'Viewing screen…');

        // Mixed screenshot + swipe + click -> "Interacting with screen…" (NOT "Running 3 commands…").
        final interactSummary = RoomActionWhitelist.summarizeGroup(
          <HubRemoteTranscriptEntry>[screenshot, swipe, click],
        );
        expect(interactSummary.category, RoomActionCategory.device);
        expect(interactSummary.label, 'Interacting with screen…');
        expect(interactSummary.label, isNot(contains('command')));

        // Silent ambient UI tools stay hidden in Room Mode.
        expect(RoomActionWhitelist.classify(setUiMode), isNull);
        expect(RoomActionWhitelist.shouldDisplayInRoomMode(setUiMode), isFalse);
        expect(RoomActionWhitelist.classify(setCot), isNull);
        expect(RoomActionWhitelist.shouldDisplayInRoomMode(setCot), isFalse);
      },
    );

    test(
      'formatStudioHomeSubtitle keeps connected Studio copy concise without truncation bloat',
      () {
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: false,
            connectionState: HubRelayConnectionState.connected,
            deviceCount: 2,
          ),
          'Studio · 2 devices',
        );
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: false,
            connectionState: HubRelayConnectionState.connected,
            deviceCount: 1,
          ),
          'Studio · 1 device',
        );
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: false,
            connectionState: HubRelayConnectionState.connected,
            deviceCount: 0,
          ),
          'Studio · Ready',
        );
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: true,
            connectionState: HubRelayConnectionState.disconnected,
            deviceCount: 1,
          ),
          'Studio · Local',
        );
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: false,
            connectionState: HubRelayConnectionState.connecting,
            deviceCount: 2,
          ),
          'Studio · Connecting…',
        );
        expect(
          formatStudioHomeSubtitle(
            isLocalOnly: false,
            connectionState: HubRelayConnectionState.error,
            deviceCount: 2,
          ),
          'Studio · Reconnecting',
        );
      },
    );

    testWidgets(
      'Archipelago Home Studio pill renders concise subtitle without "Connected" bloat',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceName: 'Pixel Test',
              uiMode: PdaSettings.uiModeStudio,
            ),
          ),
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
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Studio · Connected'), findsNothing);
        expect(find.textContaining('Studio ·'), findsOneWidget);
      },
    );
  });
}
