import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_mascot_models.dart';

/// Validated decorative vector stroke parsed from a local `room_pack.json`
/// overlay. Pure data model with zero Flutter UI imports (ADR 0012).
@immutable
final class PdaRoomStrokeData {
  const PdaRoomStrokeData({
    required this.points,
    this.colorArgb,
    this.strokeWidth = 1.2,
    this.smooth = false,
  });

  final List<({double x, double y})> points;
  final int? colorArgb;
  final double strokeWidth;
  final bool smooth;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaRoomStrokeData) return false;
    if (colorArgb != other.colorArgb ||
        strokeWidth != other.strokeWidth ||
        smooth != other.smooth) {
      return false;
    }
    if (points.length != other.points.length) return false;
    for (var i = 0; i < points.length; i++) {
      if (points[i] != other.points[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(points), colorArgb, strokeWidth, smooth);
}

/// Validated pure-Dart representation of an optional local `room_pack.json`
/// style overlay.
@immutable
final class PdaRoomPackData {
  const PdaRoomPackData({
    this.colors = const <String, int>{},
    this.lightColors = const <String, int>{},
    this.curtainWarmColors = const <int>[],
    this.curtainFocusColors = const <int>[],
    this.cardRadius,
    this.bubbleRadius,
    this.transitionMs,
    this.strings = const <String, String>{},
    this.ambientWhisper,
    this.footerStrokes = const <PdaRoomStrokeData>[],
    this.mascot,
  });

  static const int _maxStrokes = 16;
  static const int _maxPointsPerStroke = 64;
  static const int _maxCurtainColors = 8;
  static const int _maxStringEntries = 128;

  static const Map<String, String> _colorKeyAliases = <String, String>{
    'paperbg': 'paperBg',
    'paper_bg': 'paperBg',
    'userslipbg': 'userSlipBg',
    'user_slip_bg': 'userSlipBg',
    'cardbg': 'cardBg',
    'card_bg': 'cardBg',
    'inkprimary': 'inkPrimary',
    'ink_primary': 'inkPrimary',
    'inksecondary': 'inkSecondary',
    'ink_secondary': 'inkSecondary',
    'inkmuted': 'inkMuted',
    'ink_muted': 'inkMuted',
    'hairlinecolor': 'hairlineColor',
    'hairline_color': 'hairlineColor',
    'accentwarm': 'accentWarm',
    'accent_warm': 'accentWarm',
    'accentfocus': 'accentFocus',
    'accent_focus': 'accentFocus',
  };

  final Map<String, int> colors;
  final Map<String, int> lightColors;
  final List<int> curtainWarmColors;
  final List<int> curtainFocusColors;
  final double? cardRadius;
  final double? bubbleRadius;
  final int? transitionMs;
  final Map<String, String> strings;
  final String? ambientWhisper;
  final List<PdaRoomStrokeData> footerStrokes;
  final PdaMascotPackConfig? mascot;

  bool get isEmpty =>
      colors.isEmpty &&
      lightColors.isEmpty &&
      curtainWarmColors.isEmpty &&
      curtainFocusColors.isEmpty &&
      cardRadius == null &&
      bubbleRadius == null &&
      transitionMs == null &&
      strings.isEmpty &&
      (ambientWhisper == null || ambientWhisper!.isEmpty) &&
      footerStrokes.isEmpty &&
      (mascot == null || !mascot!.isActive);

  /// Parses an ARGB color hex string (`#RGB`, `#ARGB`, `#RRGGBB`, `#AARRGGBB`)
  /// into a 32-bit integer, or returns `null` if invalid.
  static int? parseHexColor(Object? raw) {
    if (raw is! String) return null;
    var s = raw.trim();
    if (s.startsWith('#')) {
      s = s.substring(1);
    } else if (s.startsWith('0x') || s.startsWith('0X')) {
      s = s.substring(2);
    } else {
      return null;
    }
    if (s.isEmpty || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(s)) {
      return null;
    }
    if (s.length == 3) {
      final r = s[0] * 2;
      final g = s[1] * 2;
      final b = s[2] * 2;
      return int.tryParse('FF$r$g$b', radix: 16);
    }
    if (s.length == 4) {
      final a = s[0] * 2;
      final r = s[1] * 2;
      final g = s[2] * 2;
      final b = s[3] * 2;
      return int.tryParse('$a$r$g$b', radix: 16);
    }
    if (s.length == 6) {
      return int.tryParse('FF$s', radix: 16);
    }
    if (s.length == 8) {
      return int.tryParse(s, radix: 16);
    }
    return null;
  }

  static Map<String, int> _parseColorMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return const <String, int>{};
    final out = <String, int>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim().toLowerCase() ?? '';
      final canonical = _colorKeyAliases[key];
      if (canonical == null) continue;
      final parsed = parseHexColor(entry.value);
      if (parsed != null) {
        out[canonical] = parsed;
      }
    }
    return Map<String, int>.unmodifiable(out);
  }

  static List<int> _parseColorList(Object? raw) {
    if (raw is! List<Object?>) return const <int>[];
    final out = <int>[];
    for (final item in raw) {
      if (out.length >= _maxCurtainColors) break;
      final parsed = parseHexColor(item);
      if (parsed != null) {
        out.add(parsed);
      }
    }
    return List<int>.unmodifiable(out);
  }

  static List<({double x, double y})> _parsePointsList(Object? raw) {
    if (raw is! List<Object?>) return const <({double x, double y})>[];
    final points = <({double x, double y})>[];
    for (final item in raw) {
      if (points.length >= _maxPointsPerStroke) break;
      double? x;
      double? y;
      if (item is List<Object?> && item.length >= 2) {
        final rx = item[0];
        final ry = item[1];
        if (rx is num && ry is num) {
          x = rx.toDouble();
          y = ry.toDouble();
        }
      } else if (item is Map<Object?, Object?>) {
        final rx = item['x'];
        final ry = item['y'];
        if (rx is num && ry is num) {
          x = rx.toDouble();
          y = ry.toDouble();
        }
      }
      if (x != null && y != null && x.isFinite && y.isFinite) {
        points.add((x: x.clamp(-4.0, 64.0), y: y.clamp(-4.0, 32.0)));
      }
    }
    return points;
  }

  static final RegExp _svgPathValidCharsRe = RegExp(
    r'^(?:[ML]|[-+]?(?:\d+\.?\d*|\.\d+)|[\s,])+$',
  );
  static final RegExp _svgPathTokenRe = RegExp(
    r'[ML]|[-+]?(?:\d+\.?\d*|\.\d+)',
  );

  /// Strictly parses simple `M x y L x y ...` polyline path commands,
  /// including compact SVG syntax (`M4,12 L16,4 M24,12 L36,4`) and splitting
  /// multiple `M` subpaths into independent polylines so disconnected subpaths
  /// never bridge together. Rejects unsupported commands without throwing.
  static List<List<({double x, double y})>> _parseSimplePathSubpaths(
    String rawPath,
  ) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || !_svgPathValidCharsRe.hasMatch(trimmed)) {
      return const <List<({double x, double y})>>[];
    }

    final tokens = _svgPathTokenRe
        .allMatches(trimmed)
        .map((m) => m.group(0)!)
        .toList(growable: false);
    if (tokens.isEmpty) return const <List<({double x, double y})>>[];

    final subpaths = <List<({double x, double y})>>[];
    var current = <({double x, double y})>[];
    var i = 0;
    String? activeCmd;
    while (i < tokens.length) {
      final token = tokens[i];
      if (token == 'M') {
        if (current.length >= 2) {
          subpaths.add(List<({double x, double y})>.unmodifiable(current));
        }
        current = <({double x, double y})>[];
        activeCmd = 'M';
        i++;
        continue;
      }
      if (token == 'L') {
        if (activeCmd == null) return const <List<({double x, double y})>>[];
        activeCmd = 'L';
        i++;
        continue;
      }
      if (activeCmd == null || i + 1 >= tokens.length) {
        return const <List<({double x, double y})>>[];
      }
      final x = double.tryParse(tokens[i]);
      final y = double.tryParse(tokens[i + 1]);
      if (x == null || y == null || !x.isFinite || !y.isFinite) {
        return const <List<({double x, double y})>>[];
      }
      if (current.length < _maxPointsPerStroke) {
        current.add((x: x.clamp(-4.0, 64.0), y: y.clamp(-4.0, 32.0)));
      }
      i += 2;
      if (activeCmd == 'M') {
        activeCmd = 'L';
      }
    }
    if (current.length >= 2) {
      subpaths.add(List<({double x, double y})>.unmodifiable(current));
    }
    return subpaths;
  }

  static List<PdaRoomStrokeData> _parseFooterStrokes(Object? raw) {
    if (raw is! List<Object?>) return const <PdaRoomStrokeData>[];
    final strokes = <PdaRoomStrokeData>[];
    for (final item in raw) {
      if (strokes.length >= _maxStrokes) break;
      if (item is! Map<Object?, Object?>) continue;
      final colorArgb = parseHexColor(item['color']);
      final rawWidth = item['strokeWidth'] ?? item['stroke_width'];
      final width = rawWidth is num && rawWidth.isFinite
          ? rawWidth.toDouble().clamp(0.5, 4.0)
          : 1.2;
      final smooth = item['smooth'] == true;

      final explicitPoints = _parsePointsList(item['points']);
      if (explicitPoints.length >= 2) {
        strokes.add(
          PdaRoomStrokeData(
            points: List<({double x, double y})>.unmodifiable(explicitPoints),
            colorArgb: colorArgb,
            strokeWidth: width,
            smooth: smooth,
          ),
        );
        continue;
      }

      final rawPath = item['path'] ?? item['d'];
      if (rawPath is String && rawPath.trim().isNotEmpty) {
        final subpaths = _parseSimplePathSubpaths(rawPath);
        for (final points in subpaths) {
          if (strokes.length >= _maxStrokes) break;
          if (points.length < 2) continue;
          strokes.add(
            PdaRoomStrokeData(
              points: points,
              colorArgb: colorArgb,
              strokeWidth: width,
              smooth: smooth,
            ),
          );
        }
      }
    }
    return List<PdaRoomStrokeData>.unmodifiable(strokes);
  }

  static double? _parseBoundedDouble(
    Object? raw, {
    required double min,
    required double max,
  }) {
    if (raw is! num || !raw.isFinite) return null;
    return raw.toDouble().clamp(min, max);
  }

  static int? _parseBoundedInt(
    Object? raw, {
    required int min,
    required int max,
  }) {
    if (raw is! num || !raw.isFinite) return null;
    return raw.round().clamp(min, max);
  }

  /// Fail-safe JSON parser for `room_pack.json`. Returns `null` on malformed
  /// JSON or non-object roots; unknown keys and invalid fields are ignored.
  static PdaRoomPackData? tryParseJsonString(String raw) {
    final decoded = _decodeJsonMap(raw);
    if (decoded == null) return null;
    return _fromDecodedMap(decoded, mascot: null);
  }

  /// Async fail-safe JSON parser that also resolves optional sandboxed
  /// `"mascot"` clip assets relative to [packRootDir].
  static Future<PdaRoomPackData?> tryParseJsonStringAsync(
    String raw, {
    required String packRootDir,
  }) async {
    final decoded = _decodeJsonMap(raw);
    if (decoded == null) return null;
    final mascot = await PdaMascotPackConfig.tryResolveFromJson(
      decoded['mascot'],
      packRootDir: packRootDir,
    );
    return _fromDecodedMap(decoded, mascot: mascot);
  }

  static Map<Object?, Object?>? _decodeJsonMap(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
    if (decoded is! Map<Object?, Object?>) return null;
    return decoded;
  }

  static PdaRoomPackData? _fromDecodedMap(
    Map<Object?, Object?> decoded, {
    required PdaMascotPackConfig? mascot,
  }) {

    // Support both flat top-level color keys and nested `"colors": {...}`.
    final colors = <String, int>{
      ..._parseColorMap(decoded),
      ..._parseColorMap(decoded['colors']),
    };
    final lightColors = _parseColorMap(
      decoded['lightColors'] ?? decoded['light_colors'],
    );
    final curtainWarmColors = _parseColorList(
      decoded['curtainWarmColors'] ?? decoded['curtain_warm_colors'],
    );
    final curtainFocusColors = _parseColorList(
      decoded['curtainFocusColors'] ?? decoded['curtain_focus_colors'],
    );

    final strings = <String, String>{};
    final rawStrings = decoded['strings'];
    if (rawStrings is Map<Object?, Object?>) {
      for (final entry in rawStrings.entries) {
        if (strings.length >= _maxStringEntries) break;
        final k = entry.key?.toString().trim() ?? '';
        final v = entry.value;
        if (k.isEmpty || v is! String) continue;
        final trimmed = v.trim();
        if (trimmed.isNotEmpty) {
          strings[k] = trimmed;
        }
      }
    }

    final rawWhisper = decoded['ambientWhisper'] ?? decoded['ambient_whisper'];
    final ambientWhisper = rawWhisper is String && rawWhisper.trim().isNotEmpty
        ? rawWhisper.trim()
        : null;

    final footerStrokes = _parseFooterStrokes(
      decoded['footerStrokes'] ?? decoded['footer_strokes'],
    );

    final pack = PdaRoomPackData(
      colors: Map<String, int>.unmodifiable(colors),
      lightColors: Map<String, int>.unmodifiable(lightColors),
      curtainWarmColors: curtainWarmColors,
      curtainFocusColors: curtainFocusColors,
      cardRadius: _parseBoundedDouble(
        decoded['cardRadius'] ?? decoded['card_radius'],
        min: 0,
        max: 28,
      ),
      bubbleRadius: _parseBoundedDouble(
        decoded['bubbleRadius'] ?? decoded['bubble_radius'],
        min: 0,
        max: 28,
      ),
      transitionMs: _parseBoundedInt(
        decoded['transitionMs'] ?? decoded['transition_ms'],
        min: 100,
        max: 600,
      ),
      strings: Map<String, String>.unmodifiable(strings),
      ambientWhisper: ambientWhisper,
      footerStrokes: footerStrokes,
      mascot: mascot,
    );
    return pack.isEmpty ? null : pack;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaRoomPackData) return false;
    return mapEquals(colors, other.colors) &&
        mapEquals(lightColors, other.lightColors) &&
        listEquals(curtainWarmColors, other.curtainWarmColors) &&
        listEquals(curtainFocusColors, other.curtainFocusColors) &&
        cardRadius == other.cardRadius &&
        bubbleRadius == other.bubbleRadius &&
        transitionMs == other.transitionMs &&
        mapEquals(strings, other.strings) &&
        ambientWhisper == other.ambientWhisper &&
        listEquals(footerStrokes, other.footerStrokes) &&
        mascot == other.mascot;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(
      colors.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(
      lightColors.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAll(curtainWarmColors),
    Object.hashAll(curtainFocusColors),
    cardRadius,
    bubbleRadius,
    transitionMs,
    Object.hashAllUnordered(
      strings.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    ambientWhisper,
    Object.hashAll(footerStrokes),
    mascot,
  );
}

/// Silent local file loader for optional `room_pack.json` style overlays.
///
/// Checks paths in priority order without throwing or blocking startup:
/// 1. `<runtimeHome>/.polyglot/room_pack.json`
/// 2. `<appSupportDir>/room_pack.json`
final class PdaRoomPackLoader {
  PdaRoomPackLoader({
    this.runtimeHomeDirProvider,
    Future<Directory> Function()? supportDirProvider,
    this.candidateFilesOverride,
  }) : _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory;

  static const String _packFileName = 'room_pack.json';
  static const int _maxFileBytes = 256 * 1024;

  final String? Function()? runtimeHomeDirProvider;
  final Future<Directory> Function() _supportDirProvider;
  final Future<List<File>> Function()? candidateFilesOverride;

  PdaRoomPackData? _currentPack;
  String? _loadedPath;
  DateTime? _loadedModified;
  int? _loadedLength;
  Future<bool>? _inFlightReload;
  bool _rerunRequested = false;

  /// Currently loaded local overlay, or `null` when absent/invalid.
  PdaRoomPackData? get currentPack => _currentPack;

  Future<List<File>> _resolveCandidates() async {
    final override = candidateFilesOverride;
    if (override != null) {
      return override();
    }
    if (kIsWeb) return const <File>[];

    final candidates = <File>[];
    final seen = <String>{};

    void addCandidate(String path) {
      final clean = path.trim();
      if (clean.isEmpty) return;
      final normalized = p.normalize(clean);
      if (seen.add(normalized)) {
        candidates.add(File(normalized));
      }
    }

    Directory? supportDir;
    try {
      supportDir = await _supportDirProvider();
    } catch (_) {
      supportDir = null;
    }

    final injectedRuntimeHome = runtimeHomeDirProvider?.call()?.trim() ?? '';
    if (injectedRuntimeHome.isNotEmpty) {
      addCandidate(p.join(injectedRuntimeHome, '.polyglot', _packFileName));
    } else if (Platform.isAndroid && supportDir != null) {
      addCandidate(
        p.join(supportDir.path, 'runtime', 'home', '.polyglot', _packFileName),
      );
    } else if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      final envHome =
          (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'])
              ?.trim() ??
          '';
      if (envHome.isNotEmpty) {
        addCandidate(p.join(envHome, '.polyglot', _packFileName));
      }
    }

    if (supportDir != null) {
      addCandidate(p.join(supportDir.path, _packFileName));
    }
    return candidates;
  }

  /// Checks candidate overlay files using lightweight `stat()` checks (following
  /// symlinks to inspect the real target file's path, mtime, and byte size) and
  /// reloads only when the resolved target file changed.
  ///
  /// Serializes overlapping calls via single-flight coalescing: if another
  /// reload is already in flight, schedules one trailing pass after it finishes
  /// so concurrent calls can never clobber newer state with stale data or
  /// starve under rapid event bursts.
  ///
  /// Returns `true` when [currentPack] changed. Never throws.
  Future<bool> reloadIfChanged() {
    final existing = _inFlightReload;
    if (existing != null) {
      _rerunRequested = true;
      return existing;
    }
    final completer = Completer<bool>();
    _inFlightReload = completer.future;
    unawaited(_runCoalescedReload(completer));
    return completer.future;
  }

  Future<void> _runCoalescedReload(Completer<bool> completer) async {
    final initialPack = _currentPack;
    var stagedPack = initialPack;
    var changed = false;
    try {
      do {
        _rerunRequested = false;
        stagedPack = await _reloadOnce(stagedPack);
      } while (_rerunRequested);
      _currentPack = stagedPack;
      changed = _currentPack != initialPack;
    } catch (_) {
      changed = false;
    } finally {
      _inFlightReload = null;
      if (!completer.isCompleted) {
        completer.complete(changed);
      }
    }
  }

  Future<PdaRoomPackData?> _reloadOnce(PdaRoomPackData? current) async {
    try {
      final candidates = await _resolveCandidates();
      String? activeResolvedPath;
      FileStat? activeStat;
      for (final file in candidates) {
        try {
          // Resolve symlinks (relative or absolute) before stat() so edits to
          // a symlinked target file or retargeted symlinks are detected
          // accurately across both POSIX and Windows.
          final resolvedPath = await file.resolveSymbolicLinks();
          final stat = await FileStat.stat(resolvedPath);
          if (stat.type == FileSystemEntityType.file) {
            activeResolvedPath = resolvedPath;
            activeStat = stat;
            break;
          }
        } catch (_) {
          // Ignore missing, dangling symlink, or inaccessible candidate paths.
        }
      }

      if (activeResolvedPath == null || activeStat == null) {
        _loadedPath = null;
        _loadedModified = null;
        _loadedLength = null;
        return null;
      }

      if (_loadedPath == activeResolvedPath &&
          _loadedModified == activeStat.modified &&
          _loadedLength == activeStat.size) {
        return current;
      }

      PdaRoomPackData? nextPack;
      if (activeStat.size > 0 && activeStat.size <= _maxFileBytes) {
        final List<int> bytes;
        try {
          bytes = await File(activeResolvedPath).readAsBytes();
        } catch (_) {
          // Transient I/O failure (e.g. mid-write sharing violation or atomic
          // rename race): keep the current pack and stat cache intact so the
          // next event retries cleanly.
          return current;
        }
        try {
          nextPack = await PdaRoomPackData.tryParseJsonStringAsync(
            utf8.decode(bytes),
            packRootDir: p.dirname(activeResolvedPath),
          );
        } on FormatException {
          nextPack = null;
        }
      }

      _loadedPath = activeResolvedPath;
      _loadedModified = activeStat.modified;
      _loadedLength = activeStat.size;
      return nextPack;
    } catch (_) {
      return current;
    }
  }
}
