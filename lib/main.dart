import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'state/pda_controller.dart';
import 'state/pda_diagnostics_log.dart';
import 'ui/pda_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  PdaDiagnosticsLog.instance.installGlobalHooks();
  PdaDiagnosticsLog.instance.info('app', 'Polyglot PDA starting');
  registerPolyglotUiKitLicenses();

  final controller = PdaController();
  unawaited(controller.init());

  runApp(PdaApp(controller: controller));
}
