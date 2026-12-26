import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/pda_app.dart';
import 'package:polyglot_mobile/ui/settings/developer_diagnostics_screen.dart';
import 'package:polyglot_mobile/ui/settings/settings_screen.dart';
import 'package:polyglot_mobile/ui/widgets/aerospace_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/chat_session_actions_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

Widget _wrapScreen(
  Widget child, {
  Brightness brightness = Brightness.dark,
  String accentId = 'supernova',
}) {
  final base = buildPolyglotTheme(
    brightness: brightness,
    accentId: accentId,
  );
  final sheetBg =
      base.extension<PolyglotColors>()?.bgElevated ?? base.colorScheme.surface;
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: accentId,
    child: MaterialApp(
      theme: base.copyWith(
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: sheetBg,
          modalBackgroundColor: sheetBg,
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
        ),
      ),
      home: child,
    ),
  );
}

Future<PdaController> _makeController({
  String themeMode = 'dark',
  String accentId = 'supernova',
  bool paired = true,
  String uiMode = PdaSettings.uiModeStudio,
}) async {
  final store = MemoryPdaSettingsStore(
    paired
        ? PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Pixel Test',
            themeMode: themeMode,
            accentId: accentId,
            uiMode: uiMode,
          )
        : PdaSettings(
            deviceName: 'Pixel Test',
            themeMode: themeMode,
            accentId: accentId,
            uiMode: uiMode,
          ),
  );
  final controller = PdaController(
    settingsStore: store,
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('ADR 0012 Wave 2B: Dynamic Theme & Aerospace Sheet', () {
    testWidgets(
      'SettingsScreen and showAerospaceSheet update background immediately on Dark/Light toggle',
      (tester) async {
        final controller = await _makeController(themeMode: 'light');
        addTearDown(controller.dispose);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
          ),
        ]);

        final lightColors = buildPolyglotTheme(
          brightness: Brightness.light,
          accentId: 'supernova',
        ).extension<PolyglotColors>()!;
        final darkColors = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        ).extension<PolyglotColors>()!;

        await tester.pumpWidget(PdaApp(controller: controller));
        await tester.pumpAndSettle();

        // Open full-screen SettingsScreen via Home Settings Constellation.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-buoy-settings')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        Scaffold settingsScaffold() => tester.widget<Scaffold>(
          find.byKey(const ValueKey<String>('settings-screen-scaffold')),
        );

        expect(settingsScaffold().backgroundColor, lightColors.bgCanvas);

        // Toggle Light -> Dark while SettingsScreen stays open.
        await controller.setThemeMode('dark');
        await tester.pumpAndSettle();
        expect(settingsScaffold().backgroundColor, darkColors.bgCanvas);

        // Switch back to Light, then open a showAerospaceSheet and toggle
        // Light -> Dark while the bottom sheet stays open.
        await controller.setThemeMode('light');
        await tester.pumpAndSettle();
        expect(settingsScaffold().backgroundColor, lightColors.bgCanvas);

        final settingsCtx = tester.element(find.byType(SettingsScreen));
        unawaited(
          showAerospaceSheet<void>(
            context: settingsCtx,
            maxHeightFactor: null,
            builder: (_) => const SizedBox(
              key: ValueKey<String>('dynamic-theme-sheet-body'),
              height: 160,
              child: Center(child: Text('Live Sheet')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Live Sheet'), findsOneWidget);

        Material sheetMaterial() => tester.widget<Material>(
          find
              .ancestor(
                of: find.byKey(
                  const ValueKey<String>('dynamic-theme-sheet-body'),
                ),
                matching: find.byType(Material),
              )
              .first,
        );

        expect(sheetMaterial().color, lightColors.bgElevated);

        await controller.setThemeMode('dark');
        await tester.pumpAndSettle();
        expect(sheetMaterial().color, darkColors.bgElevated);
      },
    );
  });

  group('ADR 0012 Wave 2B: User-First Settings IA & Developer Sub-Screen', () {
    testWidgets(
      'SettingsScreen places Appearance before Developer & Diagnostics, removes jargon, and navigates to DeveloperDiagnosticsScreen',
      (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapScreen(SettingsScreen(controller: controller)),
          );
          await tester.pumpAndSettle();

          // Top section is Appearance with Theme controls.
          final appearanceTop = tester.getTopLeft(find.text('Appearance')).dy;
          final themeTop = tester.getTopLeft(find.text('Theme')).dy;
          expect(appearanceTop, lessThan(themeTop));

          // Primary Settings must not expose raw engineering jargon.
          final scrollable = find.byType(Scrollable).last;
          for (final jargon in const <String>[
            'OOM 200',
            'execve',
            'No-ADB',
            'pu_*',
            'L0 ·',
            'L1 ·',
            'L2 ·',
            'L3 ·',
          ]) {
            expect(find.textContaining(jargon), findsNothing);
          }

          // Scroll to Background Keep-Alive and assert plain human labels.
          final keepAliveCard = find.byKey(
            const ValueKey<String>('settings-keep-alive-card'),
          );
          await tester.scrollUntilVisible(
            keepAliveCard,
            250,
            scrollable: scrollable,
          );
          expect(find.text('Off'), findsOneWidget);
          expect(find.text('Active'), findsWidgets);
          expect(find.text('Standby'), findsOneWidget);
          expect(find.text('Always On'), findsOneWidget);
          expect(find.textContaining('OOM 200'), findsNothing);
          expect(find.textContaining('execve'), findsNothing);

          // Scroll to bottom Developer & Diagnostics navigation row.
          final devRow = find.byKey(
            const ValueKey<String>('settings-developer-diagnostics-row'),
          );
          await tester.scrollUntilVisible(devRow, 250, scrollable: scrollable);
          expect(devRow, findsOneWidget);

          // Tap Developer & Diagnostics and verify sub-screen renders probes.
          await tester.tap(devRow);
          await tester.pumpAndSettle();

          expect(find.byType(DeveloperDiagnosticsScreen), findsOneWidget);
          expect(find.text('On-Device Engine (Local)'), findsOneWidget);
          expect(find.textContaining('acpd-ffi:'), findsOneWidget);
          expect(find.textContaining('filesDir execve:'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('dev-exec-probe-btn')),
            findsOneWidget,
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('ADR 0012 Wave 2B: Home IA Redesign', () {
    testWidgets(
      'Prioritizes This Phone (Local), strips FFI/aarch64 jargon, collapses empty folders, filters via search, exposes FAB and Rename/Delete',
      (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        final semanticsHandle = tester.ensureSemantics();
        try {
          // Intentionally supply Remote BEFORE Local to assert local-first sort.
          controller.setNodesForTesting(<HubNodeInfo>[
            const HubNodeInfo(
              nodeId: 'node-desktop-1',
              name: 'Workstation',
              kind: 'desktop',
              platform: 'linux',
              arch: 'x86_64',
              online: true,
              projects: <HubRemoteProject>[
                HubRemoteProject(
                  id: 'proj-alpha',
                  displayName: 'AlphaRepo',
                  rootPath: '/home/dev/AlphaRepo',
                ),
                HubRemoteProject(
                  id: 'proj-empty',
                  displayName: 'EmptySandbox',
                  rootPath: '/home/dev/EmptySandbox',
                ),
              ],
              sessions: <HubRemoteSession>[
                HubRemoteSession(
                  id: 'sess-remote-1',
                  nodeId: 'node-desktop-1',
                  title: 'Refactor Telemetry Pipeline',
                  agentId: 'codex',
                  status: 'idle',
                  workspacePath: '/home/dev/AlphaRepo',
                  entryCount: 12,
                ),
              ],
            ),
            const HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              platform: 'android',
              arch: 'aarch64',
              online: true,
              sessions: <HubRemoteSession>[
                HubRemoteSession(
                  id: 'sess-local-1',
                  nodeId: kLocalPhoneNodeId,
                  title: 'On-Device Notes Draft',
                  agentId: 'agy',
                  status: 'idle',
                  entryCount: 4,
                ),
              ],
            ),
          ]);

          await tester.pumpWidget(
            _wrapScreen(NodesSessionsScreen(controller: controller)),
          );
          await tester.pumpAndSettle();

          // 1. Top Crown matches canonical crown geometry, This Phone (Local) precedes remote Desktop in DEVICE fission, & Settings buoy is reachable.
          final crownSize = tester.getSize(
            find.byKey(const ValueKey<String>('home-top-arc-dial')),
          );
          expect(crownSize.width, greaterThanOrEqualTo(44));
          expect(crownSize.height, greaterThanOrEqualTo(34));

          await tester.tap(
            find.byKey(const ValueKey<String>('home-top-arc-dial')),
          );
          await tester.pumpAndSettle();
          final settingsBuoy = find.byKey(
            const ValueKey<String>('home-buoy-settings'),
          );
          expect(settingsBuoy, findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey<String>('sky-fission-mother-hub')),
          );
          await tester.pumpAndSettle();
          final localPos = tester.getTopLeft(find.text('PHONE'));
          final remotePos = tester.getTopLeft(find.text('WORKSTATION'));
          expect(
            localPos.dy < remotePos.dy ||
                (localPos.dy == remotePos.dy && localPos.dx < remotePos.dx),
            isTrue,
          );
          await tester.tap(
            find.byKey(
              const ValueKey<String>('sky-constellation-crown-collapse'),
            ),
          );
          await tester.pumpAndSettle();

          // 2. Engineering jargon stripped from Home.
          expect(find.text('FFI v1'), findsNothing);
          expect(find.textContaining('aarch64'), findsNothing);
          expect(find.text('EmptySandbox'), findsNothing);

          // 3. Translucent Home Omnibar replaces bottom-right Material FAB & legacy + orb.
          expect(find.byType(FloatingActionButton), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('home-omnibar-island')),
            findsOneWidget,
          );

          // 4. Swipe Left on Home Omnibar morphs inline into Search, filters live, and clear restores.
          await tester.drag(
            find.byKey(const ValueKey<String>('home-omnibar-island')),
            const Offset(-110, 0),
          );
          await tester.pumpAndSettle();
          final searchField = find.byKey(
            const ValueKey<String>('home-omnibar-search-field'),
          );
          expect(searchField, findsOneWidget);
          await tester.enterText(searchField, 'Telemetry');
          await tester.pumpAndSettle();
          expect(find.text('Refactor Telemetry Pipeline'), findsOneWidget);
          expect(find.text('On-Device Notes Draft'), findsNothing);

          await tester.tap(
            find.byKey(const ValueKey<String>('home-omnibar-search-clear')),
          );
          await tester.pumpAndSettle();
          expect(find.text('On-Device Notes Draft'), findsOneWidget);

          // 6. Long-press session row opens action sheet with Pin, Rename & Delete.
          final localRow = find.byKey(
            const ValueKey<String>(
              'home-session-row-$kLocalPhoneNodeId-sess-local-1',
            ),
          );
          await tester.longPress(localRow);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('home-session-action-pin')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('home-session-action-rename')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('home-session-action-delete')),
            findsOneWidget,
          );

          // Rename session.
          await tester.tap(
            find.byKey(const ValueKey<String>('home-session-action-rename')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey<String>('rename-session-input')),
            'Renamed Local Chat',
          );
          await tester.tap(
            find.byKey(const ValueKey<String>('rename-session-confirm')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Renamed Local Chat'), findsOneWidget);

          // Delete session with confirmation.
          await tester.longPress(localRow);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('home-session-action-delete')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Delete Session?'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('delete-session-confirm')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Renamed Local Chat'), findsNothing);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('ADR 0012 Wave 2B: Chat Actions, Activity Grouping & Semantics', () {
    testWidgets(
      'Groups consecutive completed tool calls in ActivityStepGroupCard, exposes Session Actions & Info with Markdown copy, and sets Semantics',
      (tester) async {
        String? copiedClipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                copiedClipboardText = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final controller = await _makeController();
        addTearDown(controller.dispose);

        final semanticsHandle = tester.ensureSemantics();
        try {
          controller.setNodesForTesting(const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              platform: 'android',
              arch: 'aarch64',
              online: true,
              sessions: <HubRemoteSession>[
                HubRemoteSession(
                  id: 'sess-chat-2b',
                  nodeId: kLocalPhoneNodeId,
                  title: 'Wave 2B Ergonomics',
                  agentId: 'agy',
                  status: 'idle',
                  workspacePath: '/home/dev/polyglot-mobile',
                  currentModelLabel: 'Gemini Pro',
                  entryCount: 5,
                ),
              ],
            ),
          ]);

          controller.mirrorStore.handleSessionSnapshot(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: kLocalPhoneNodeId,
              payload: <String, Object?>{
                'sessionId': 'sess-chat-2b',
                'seq': 5,
                'header': <String, Object?>{
                  'id': 'sess-chat-2b',
                  'nodeId': kLocalPhoneNodeId,
                  'title': 'Wave 2B Ergonomics',
                  'agentId': 'agy',
                  'status': 'idle',
                  'workspacePath': '/home/dev/polyglot-mobile',
                  'currentModelLabel': 'Gemini Pro',
                  'entryCount': 5,
                },
                'entries': <Object?>[
                  <String, Object?>{
                    'id': 'u1',
                    'type': 'user_prompt',
                    'text': 'Inspect project files',
                    'timestamp': '2026-12-22T12:00:00Z',
                  },
                  <String, Object?>{
                    'id': 't1',
                    'type': 'tool_call',
                    'title': 'File /home/dev/lib/a.dart',
                    'status': 'completed',
                    'timestamp': '2026-12-22T12:00:01Z',
                  },
                  <String, Object?>{
                    'id': 't2',
                    'type': 'tool_call',
                    'title': 'File /home/dev/lib/b.dart',
                    'status': 'completed',
                    'timestamp': '2026-12-22T12:00:02Z',
                  },
                  <String, Object?>{
                    'id': 't3',
                    'type': 'tool_call',
                    'title': 'flutter analyze',
                    'status': 'completed',
                    'timestamp': '2026-12-22T12:00:03Z',
                  },
                  <String, Object?>{
                    'id': 'a1',
                    'type': kWireAssistantMessage,
                    'text': 'All three checks completed cleanly.',
                    'modelLabel': 'Gemini Pro',
                    'timestamp': '2026-12-22T12:00:04Z',
                  },
                ],
              },
            ),
          );

          await tester.runAsync<void>(
            () => controller.setUiMode(PdaSettings.uiModeStudio),
          );

          await tester.pumpWidget(
            _wrapScreen(
              ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-chat-2b',
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Consecutive completed tool calls render inside ActivityStepGroupCard.
          expect(find.byType(ActivityStepGroupCard), findsOneWidget);
          expect(find.text('3 tool calls'), findsOneWidget);

          // Expand the group and verify individual steps appear.
          await tester.tap(find.byType(ActivityStepGroupCard));
          await tester.pumpAndSettle();
          expect(find.text('Read a.dart'), findsOneWidget);
          expect(find.text('Read b.dart'), findsOneWidget);

          // 2. Permanent composer pill strip and resting controls are retired;
          //    key Chat Semantics exist on the lone Solo Composer island.
          expect(
            find.byKey(const ValueKey<String>('composer-cfg-mode')),
            findsNothing,
          );
          expect(find.bySemanticsLabel('Message input'), findsWidgets);

          // 3. Open borderless SETTINGS via Top Arc dial -> tap More -> Session Actions & Info.
          await tester.tap(
            find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('settings-buoy-more')),
          );
          await tester.pumpAndSettle();

          expect(find.text('Session Actions & Info'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('chat-session-info-card')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-action-rename')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-action-copy-transcript')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-action-compact')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-action-delete')),
            findsOneWidget,
          );

          // Copy transcript exports clean Markdown to clipboard.
          await tester.tap(
            find.byKey(const ValueKey<String>('chat-action-copy-transcript')),
          );
          await tester.pumpAndSettle();
          expect(copiedClipboardText, isNotNull);
          expect(copiedClipboardText, contains('# Wave 2B Ergonomics'));
          expect(copiedClipboardText, contains('Inspect project files'));
          expect(
            copiedClipboardText,
            contains('All three checks completed cleanly.'),
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    test('formatTranscriptAsMarkdown formats metadata and turns cleanly', () {
      final md = formatTranscriptAsMarkdown(
        title: 'Release Checklist',
        nodeName: kLocalPhoneNodeName,
        modelLabel: 'Gemini Pro',
        workspacePath: '/home/dev/app',
        entries: <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(
            id: '1',
            type: 'user_prompt',
            text: 'Run tests',
            timestamp: DateTime.utc(2026, 12, 22, 12, 0, 0),
          ),
          HubRemoteTranscriptEntry(
            id: '2',
            type: 'tool_call',
            title: 'flutter test',
            status: 'completed',
            timestamp: DateTime.utc(2026, 12, 22, 12, 0, 1),
          ),
          HubRemoteTranscriptEntry(
            id: '3',
            type: kWireAssistantMessage,
            text: 'Passed 120/120.',
            timestamp: DateTime.utc(2026, 12, 22, 12, 0, 2),
          ),
        ],
      );
      expect(md, contains('# Release Checklist'));
      expect(md, contains('Device: $kLocalPhoneNodeName'));
      expect(md, contains('## User'));
      expect(md, contains('Run tests'));
      expect(md, contains('### Tool: flutter test'));
      expect(md, contains('## Assistant'));
      expect(md, contains('Passed 120/120.'));
    });
  });
}
