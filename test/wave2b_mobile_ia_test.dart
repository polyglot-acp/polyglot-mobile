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
import 'package:polyglot_mobile/ui/widgets/aerospace_controls.dart';
import 'package:polyglot_mobile/ui/widgets/aerospace_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/chat_session_actions_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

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
  String homeMode = PdaSettings.uiModeStudio,
}) async {
  final store = MemoryPdaSettingsStore(
    paired
        ? PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Pixel Test',
            themeMode: themeMode,
            accentId: accentId,
            homeMode: homeMode,
          )
        : PdaSettings(
            deviceName: 'Pixel Test',
            themeMode: themeMode,
            accentId: accentId,
            homeMode: homeMode,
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

        // Open full-screen SettingsScreen via Home AppBar button.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-button')),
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

          // 1. This Phone (Local) renders above remote Desktop node.
          final localY = tester.getTopLeft(find.text(kLocalPhoneNodeName)).dy;
          final remoteY = tester.getTopLeft(find.text('Workstation')).dy;
          expect(localY, lessThan(remoteY));

          // 2. Engineering jargon stripped from Home node headers.
          expect(find.text('FFI v1'), findsNothing);
          expect(find.textContaining('aarch64'), findsNothing);

          // 3. Settings button uses standard settings_outlined icon & >=48dp target.
          final settingsBtn = find.byKey(
            const ValueKey<String>('home-settings-button'),
          );
          expect(
            find.descendant(
              of: settingsBtn,
              matching: find.byIcon(Icons.settings_outlined),
            ),
            findsOneWidget,
          );
          final settingsSize = tester.getSize(settingsBtn);
          expect(settingsSize.width, greaterThanOrEqualTo(48));
          expect(settingsSize.height, greaterThanOrEqualTo(48));

          // 4. New Chat FAB exists with Semantics label.
          expect(
            find.byKey(const ValueKey<String>('home-new-chat-fab')),
            findsOneWidget,
          );
          expect(find.bySemanticsLabel('New Chat'), findsWidgets);

          // 5. Empty 0-session folder collapsed behind Empty workspace footer.
          expect(find.text('EmptySandbox'), findsNothing);
          final emptyFooter = find.byKey(
            const ValueKey<String>('node-empty-folders-node-desktop-1'),
          );
          await tester.scrollUntilVisible(
            emptyFooter,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Empty workspace (1)'), findsOneWidget);
          await tester.tap(emptyFooter);
          await tester.pumpAndSettle();
          expect(find.text('EmptySandbox'), findsOneWidget);

          // 6. Search bar filters sessions live and clear restores them.
          final searchField = find.byKey(
            const ValueKey<String>('home-search-field'),
          );
          await tester.enterText(searchField, 'Telemetry');
          await tester.pumpAndSettle();
          expect(find.text('Refactor Telemetry Pipeline'), findsOneWidget);
          expect(find.text('On-Device Notes Draft'), findsNothing);

          await tester.tap(
            find.byKey(const ValueKey<String>('home-search-clear')),
          );
          await tester.pumpAndSettle();
          expect(find.text('On-Device Notes Draft'), findsOneWidget);

          // 7. Session action menu exposes Rename & Delete and mutates session.
          final actionBtn = find.byKey(
            const ValueKey<String>(
              'session-actions-$kLocalPhoneNodeId-sess-local-1',
            ),
          );
          expect(tester.getSize(actionBtn).width, greaterThanOrEqualTo(44));
          expect(tester.getSize(actionBtn).height, greaterThanOrEqualTo(44));
          await tester.tap(actionBtn);
          await tester.pumpAndSettle();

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
          await tester.tap(actionBtn);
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
                    'type': 'agent_message',
                    'text': 'All three checks completed cleanly.',
                    'modelLabel': 'Gemini Pro',
                    'timestamp': '2026-12-22T12:00:04Z',
                  },
                ],
              },
            ),
          );

          await tester.runAsync(
            () => controller.setSessionUiMode(
              kLocalPhoneNodeId,
              'sess-chat-2b',
              PdaSettings.uiModeStudio,
            ),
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

          // 2. Composer strip uses HorizontalFadeStrip and >=44dp pill targets.
          expect(find.byType(HorizontalFadeStrip), findsOneWidget);
          final permPill = find.byKey(
            const ValueKey<String>('composer-cfg-mode'),
          );
          expect(tester.getSize(permPill).height, greaterThanOrEqualTo(44));

          // 3. Key Chat Semantics labels exist.
          expect(find.bySemanticsLabel('Session actions'), findsWidgets);
          expect(find.bySemanticsLabel('Send message'), findsWidgets);

          // 4. Open Session Actions & Info sheet from AppBar menu.
          await tester.tap(
            find.byKey(const ValueKey<String>('chat-session-actions-btn')),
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
            type: 'agent_message',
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
