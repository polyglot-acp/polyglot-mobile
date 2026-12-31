import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';
import '../state/pda_room_pack_loader.dart';
import '../state/pda_settings_store.dart';
import 'nodes_sessions_screen.dart';
import 'pairing_screen.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/room_style.dart';

/// Root Aerospace Flutter application for Polyglot PDA (ADR 0011).
///
/// Rebuilds [MaterialApp] and caches [ThemeData] only when top-level routing or
/// appearance preferences change, preventing streaming transcript deltas from
/// triggering full application theme rebuilds.
final class PdaApp extends StatefulWidget {
  const PdaApp({super.key, required this.controller});

  final PdaController controller;

  @override
  State<PdaApp> createState() => _PdaAppState();
}

final class _PdaAppState extends State<PdaApp> with WidgetsBindingObserver {
  late bool _initialized;
  late bool _isPaired;
  late bool _localOnlyMode;
  late String _themeMode;
  late String _accentId;
  late String _uiMode;
  PdaRoomPackData? _roomPack;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncFromController(rebuildThemes: true);
    widget.controller.settingsListenable.addListener(_onControllerChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.controller.handleAppResumed();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      widget.controller.handleAppBackgrounded();
    }
  }

  @override
  void didHaveMemoryPressure() {
    widget.controller.handleMemoryPressure();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  @override
  void didUpdateWidget(covariant PdaApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.settingsListenable.removeListener(
        _onControllerChanged,
      );
      widget.controller.settingsListenable.addListener(_onControllerChanged);
      _syncFromController(rebuildThemes: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.settingsListenable.removeListener(_onControllerChanged);
    super.dispose();
  }

  static SystemUiOverlayStyle _overlayStyleFor(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static ThemeData _buildMobileTheme({
    required Brightness brightness,
    required String accentId,
    required String uiMode,
    required PdaRoomPackData? roomPack,
  }) {
    final accent = AccentPreset.byId(accentId);
    final colors = brightness == Brightness.dark
        ? PolyglotColors.dark(accent)
        : PolyglotColors.light(accent);
    final highlightAlpha = brightness == Brightness.dark ? 0.08 : 0.06;
    final base = buildPolyglotTheme(
      brightness: brightness,
      accentId: accentId,
      splashFactory: InkRipple.splashFactory,
      highlightColor: colors.textPrimary.withValues(alpha: highlightAlpha),
    );
    final surface = PolyglotSurfaceTheme.resolve(
      isRoomMode: uiMode == PdaSettings.uiModeRoom,
      roomStyle: RoomStyle.fromPack(roomPack, brightness: brightness),
      colors: colors,
    );
    final mergedExtensions = Map<Object, ThemeExtension<dynamic>>.of(
      base.extensions,
    )..[PolyglotSurfaceTheme] = surface;
    final overlay = _overlayStyleFor(brightness);
    final sheetBg = colors.bgElevated;
    return base.copyWith(
      extensions: mergedExtensions.values,
      appBarTheme: base.appBarTheme.copyWith(systemOverlayStyle: overlay),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: sheetBg,
        modalBackgroundColor: sheetBg,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
    );
  }

  void _syncFromController({required bool rebuildThemes}) {
    final ctrl = widget.controller;
    final settings = ctrl.settings;
    _initialized = ctrl.initialized;
    _isPaired = ctrl.isPaired;
    _localOnlyMode = ctrl.localOnlyMode;
    _themeMode = settings.themeMode;
    _accentId = settings.accentId;
    _uiMode = ctrl.uiMode;
    _roomPack = ctrl.roomPack;
    if (rebuildThemes) {
      _lightTheme = _buildMobileTheme(
        brightness: Brightness.light,
        accentId: _accentId,
        uiMode: _uiMode,
        roomPack: _roomPack,
      );
      _darkTheme = _buildMobileTheme(
        brightness: Brightness.dark,
        accentId: _accentId,
        uiMode: _uiMode,
        roomPack: _roomPack,
      );
    }
  }

  void _onControllerChanged() {
    final ctrl = widget.controller;
    final settings = ctrl.settings;
    final themeInputsChanged =
        settings.accentId != _accentId ||
        ctrl.uiMode != _uiMode ||
        ctrl.roomPack != _roomPack;
    final rootChanged =
        ctrl.initialized != _initialized ||
        ctrl.isPaired != _isPaired ||
        ctrl.localOnlyMode != _localOnlyMode ||
        settings.themeMode != _themeMode ||
        themeInputsChanged;
    if (!rootChanged) return;
    setState(() {
      _syncFromController(rebuildThemes: themeInputsChanged);
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = switch (_themeMode) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
    return PolyglotWindowScope(
      isWindowFocused: true,
      glowEnabled: true,
      fileIconThemeId: 'catppuccin',
      accentId: _accentId,
      child: MaterialApp(
        title: 'Polyglot PDA',
        debugShowCheckedModeBanner: false,
        themeMode: themeMode,
        theme: _lightTheme,
        darkTheme: _darkTheme,
        themeAnimationDuration: Duration.zero,
        builder: (context, child) {
          final disableAnimations = MediaQuery.disableAnimationsOf(context);
          final theme = Theme.of(context);
          final overlay = _overlayStyleFor(theme.brightness);
          return AnimatedTheme(
            key: const ValueKey<String>('pda-surface-animated-theme'),
            data: theme,
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: overlay,
              child: child ?? const SizedBox.shrink(),
            ),
          );
        },
        home: !_initialized
            ? const _BootSplash()
            : (_isPaired || _localOnlyMode)
            ? NodesSessionsScreen(controller: widget.controller)
            : PairingScreen(controller: widget.controller),
      ),
    );
  }
}

final class _BootSplash extends StatelessWidget {
  const _BootSplash();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Scaffold(
      backgroundColor: colors.bgCanvas,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            StatusDot(color: colors.accentPrimary, size: 10, pulsing: true),
            const SizedBox(height: 12),
            Text(
              'Polyglot PDA',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}
