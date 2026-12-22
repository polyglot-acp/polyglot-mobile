import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Opens a themed Aerospace modal bottom sheet that reacts live to runtime
/// Light/Dark and Accent changes.
///
/// Unlike raw `showModalBottomSheet(..., backgroundColor: colors.bgElevated)`,
/// this helper never captures a static [backgroundColor] at open time. Instead
/// it defers background painting to the active `ThemeData.bottomSheetTheme` and
/// resolves `sheetCtx.colors.bgElevated` dynamically inside the sheet's own
/// [BuildContext].
Future<T?> showAerospaceSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  double? maxHeightFactor = 0.88,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
}) {
  final BoxConstraints? constraints = maxHeightFactor == null
      ? null
      : BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * maxHeightFactor,
        );
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useRootNavigator: useRootNavigator,
    constraints: constraints,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) => Material(
      color: sheetCtx.colors.bgElevated,
      surfaceTintColor: Colors.transparent,
      child: builder(sheetCtx),
    ),
  );
}
