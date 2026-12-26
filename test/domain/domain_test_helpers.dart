import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Shared minimal Material + PolyglotWindowScope test harness for domain widget
/// invariant suites.
Widget wrapDomainTestApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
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
      home: disableAnimations
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: home,
            )
          : home,
    ),
  );
}

/// Constructs a lightweight [PdaRelayHostBridge] stub with deterministic no-op
/// defaults for domain invariant tests.
PdaRelayHostBridge createTestRelayBridge({
  required LocalAcpdService localAcpd,
  required PdaMcpServer mcpServer,
  bool isConnected = false,
  bool isRegisteredAsNode = false,
  bool isShareEnabled = false,
  String localNodeId = kLocalPhoneNodeId,
  String localDeviceName = kLocalPhoneNodeName,
  void Function(HubEnvelope envelope)? sendEnvelope,
}) {
  return PdaRelayHostBridge(
    getLocalAcpd: () => localAcpd,
    getMcpServer: () => mcpServer,
    isConnected: () => isConnected,
    isRegisteredAsNode: () => isRegisteredAsNode,
    isShareEnabled: () => isShareEnabled,
    getLocalNodeId: () => localNodeId,
    getLocalDeviceName: () => localDeviceName,
    getAppVersion: () => '0.1.0-test',
    isPhoneUseExposed: () => false,
    sendEnvelope: sendEnvelope ?? (_) {},
    sendCorrelatedRpc: (
      _, {
      Duration timeout = const Duration(seconds: 5),
      required String timeoutMessage,
    }) async => const <String, Object?>{'ok': true},
    markRegisteredAsNode: () {},
    listLocalSkills: ({String? workspacePath}) async =>
        const <HubRemoteSkillSummary>[],
    availableCommandsForLocal: ({String? agentId}) =>
        const <HubRemoteCommandSummary>[],
    onStateChanged: () {},
  );
}
