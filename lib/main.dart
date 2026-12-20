import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'state/pda_controller.dart';
import 'ui/pda_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerPolyglotUiKitLicenses();

  final controller = PdaController();
  unawaited(controller.init());

  runApp(PdaApp(controller: controller));
}
