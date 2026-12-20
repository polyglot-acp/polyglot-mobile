import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapScreen(Widget child) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'anthropic',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'anthropic',
      ),
      home: child,
    ),
  );
}

void main() {
  test('LocalRuntimeDiagnostics copyWith preserves and clears ffiError', () {
    const base = LocalRuntimeDiagnostics(
      ffiLoaded: false,
      ffiError: 'missing so',
    );
    final loaded = base.copyWith(
      ffiLoaded: true,
      protocolVersion: 1,
      platform: 'android',
      arch: 'aarch64',
      execProbeState: LocalExecProbeState.passed,
      execProbeDetail: 'ELF execve() OK',
      clearFfiError: true,
    );

    expect(loaded.ffiLoaded, isTrue);
    expect(loaded.protocolVersion, 1);
    expect(loaded.platform, 'android');
    expect(loaded.arch, 'aarch64');
    expect(loaded.execProbeState, LocalExecProbeState.passed);
    expect(loaded.ffiError, isNull);
  });

  testWidgets('NodesSessionsScreen renders Local Node and Settings diagnostics', (
    tester,
  ) async {
    final store = MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Test Phone',
      ),
    );
    final controller = PdaController(
      settingsStore: store,
      autoReconnect: false,
      enableLocalAcpd: false,
    );
    await controller.init(autoConnect: false);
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

    await tester.pumpWidget(_wrapScreen(NodesSessionsScreen(controller: controller)));
    await tester.pumpAndSettle();

    expect(find.text(kLocalPhoneNodeName), findsOneWidget);
    expect(find.text('Local Node · android · aarch64'), findsOneWidget);
    expect(find.text('FFI v1'), findsOneWidget);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('On-Device Engine (Local)'), findsOneWidget);
    expect(find.textContaining('acpd-ffi:'), findsOneWidget);
    expect(find.textContaining('filesDir execve:'), findsOneWidget);

    controller.dispose();
  });
}
