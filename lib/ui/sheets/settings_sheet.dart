import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../state/pda_controller.dart';
import '../settings/settings_screen.dart';

/// Backward-compatible entry point that navigates to the full-screen
/// [SettingsScreen] (promoted from a modal bottom sheet in ADR 0012 Wave 2B).
void showPdaSettingsSheet(BuildContext context, PdaController controller) {
  unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(controller: controller),
      ),
    ),
  );
}
