import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Typed animation slots supported by the optional `mascot` section of a local
/// `room_pack.json` overlay.
///
/// Public-repo generic protocol: no hardcoded character names, personas, or
/// bundled binary media. Each slot resolves strictly against validated files
/// inside the local `room_pack.json` root directory.
enum PdaMascotSlot {
  idleSit('idleSit'),
  watchTyping('watchTyping'),
  stealthPeek('stealthPeek'),
  curtainTug('curtainTug'),
  thinkingTea('thinkingTea'),
  tailPoked429('tailPoked429');

  const PdaMascotSlot(this.jsonKey);

  /// Exact canonical key inside `mascot.clips` in `room_pack.json`.
  final String jsonKey;
}

/// Resolved, sandbox-verified local clip descriptor for a single
/// [PdaMascotSlot]. Pure Dart with zero Flutter widget imports (ADR 0012).
@immutable
final class PdaMascotClipSpec {
  const PdaMascotClipSpec({
    required this.slot,
    required this.resolvedPath,
    required this.fileLength,
    required this.modifiedEpochMs,
    this.rimOverlapDp = 6.0,
    this.topOverlapDp = 6.0,
    this.scale = 1.0,
  });

  final PdaMascotSlot slot;
  final String resolvedPath;
  final int fileLength;
  final int modifiedEpochMs;

  /// Vertical overlap (in logical pixels) letting paws or hems drape naturally
  /// onto the composer island rim.
  final double rimOverlapDp;

  /// Vertical overlap (in logical pixels) tucking a top-anchored clip flush
  /// into the top crown edge.
  final double topOverlapDp;

  /// Per-clip scale multiplier (`0.6..1.5`).
  final double scale;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaMascotClipSpec) return false;
    return slot == other.slot &&
        resolvedPath == other.resolvedPath &&
        fileLength == other.fileLength &&
        modifiedEpochMs == other.modifiedEpochMs &&
        rimOverlapDp == other.rimOverlapDp &&
        topOverlapDp == other.topOverlapDp &&
        scale == other.scale;
  }

  @override
  int get hashCode => Object.hash(
    slot,
    resolvedPath,
    fileLength,
    modifiedEpochMs,
    rimOverlapDp,
    topOverlapDp,
    scale,
  );
}

/// Validated pure-Dart configuration for an optional local `room_pack.json`
/// mascot stage overlay.
@immutable
final class PdaMascotPackConfig {
  const PdaMascotPackConfig({
    this.enabled = true,
    this.baseSizeDp = 92.0,
    this.composerAlignX = 0.84,
    this.clips = const <PdaMascotSlot, PdaMascotClipSpec>{},
  });

  static const int maxClipBytes = 4 * 1024 * 1024;
  static const double minBaseSizeDp = 56.0;
  static const double maxBaseSizeDp = 148.0;
  static final RegExp _windowsDrivePrefixRe = RegExp(r'^[a-zA-Z]:');

  final bool enabled;
  final double baseSizeDp;

  /// Normalized horizontal placement along the composer island width
  /// (`0.1..0.92`, where `0.84` sits toward the right side clear of the left
  /// cursor and right stop pebble).
  final double composerAlignX;
  final Map<PdaMascotSlot, PdaMascotClipSpec> clips;

  bool get isActive => enabled && clips.isNotEmpty;

  PdaMascotClipSpec? clipFor(PdaMascotSlot slot) => clips[slot];

  /// Validates that [rawRelativePath] is a safe relative path without drive
  /// prefixes, UNC shares, leading slashes, null bytes, or parent traversals.
  static bool isSafeRelativePath(String rawRelativePath) {
    final trimmed = rawRelativePath.trim();
    if (trimmed.isEmpty || trimmed.contains('\u0000')) return false;
    if (trimmed.startsWith('/') || trimmed.startsWith(r'\')) return false;
    if (trimmed.startsWith('//') || trimmed.startsWith(r'\\')) return false;
    if (_windowsDrivePrefixRe.hasMatch(trimmed)) return false;
    if (p.isAbsolute(trimmed)) return false;
    final segments = trimmed.split(RegExp(r'[/\\]+'));
    for (final seg in segments) {
      if (seg == '..') return false;
    }
    return true;
  }

  /// Verifies supported animated/static raster image magic bytes (WebP, GIF,
  /// PNG) from the first 12 header bytes of a local clip file.
  static bool hasSupportedImageHeader(List<int> header) {
    if (header.length >= 12 &&
        header[0] == 0x52 && // R
        header[1] == 0x49 && // I
        header[2] == 0x46 && // F
        header[3] == 0x46 && // F
        header[8] == 0x57 && // W
        header[9] == 0x45 && // E
        header[10] == 0x42 && // B
        header[11] == 0x50) {
      // P (RIFF....WEBP)
      return true;
    }
    if (header.length >= 6 &&
        header[0] == 0x47 && // G
        header[1] == 0x49 && // I
        header[2] == 0x46 && // F
        header[3] == 0x38 && // 8
        (header[4] == 0x37 || header[4] == 0x39) && // 7 or 9
        header[5] == 0x61) {
      // a (GIF87a / GIF89a)
      return true;
    }
    if (header.length >= 8 &&
        header[0] == 0x89 &&
        header[1] == 0x50 && // P
        header[2] == 0x4E && // N
        header[3] == 0x47 && // G
        header[4] == 0x0D &&
        header[5] == 0x0A &&
        header[6] == 0x1A &&
        header[7] == 0x0A) {
      return true;
    }
    return false;
  }

  static Future<List<int>?> _readHeaderBytes(File file) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open(mode: FileMode.read);
      return await raf.read(12);
    } catch (_) {
      return null;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static double _parseBoundedDouble(
    Object? raw, {
    required double fallback,
    required double min,
    required double max,
  }) {
    if (raw is! num || !raw.isFinite) return fallback;
    return raw.toDouble().clamp(min, max);
  }

  /// Parses and sandbox-resolves the optional `"mascot"` block of
  /// `room_pack.json` against [packRootDir].
  ///
  /// Every clip path is joined strictly inside [packRootDir], resolved through
  /// symlinks via [File.resolveSymbolicLinks], verified to remain inside the
  /// canonical [packRootDir], size-capped at [maxClipBytes], and checked for
  /// valid WebP/GIF/PNG magic bytes. Invalid or escaping entries are silently
  /// skipped; returns `null` when disabled or no valid clips remain.
  static Future<PdaMascotPackConfig?> tryResolveFromJson(
    Object? raw, {
    required String packRootDir,
  }) async {
    if (raw is! Map<Object?, Object?>) return null;
    final enabled = raw['enabled'] != false;
    if (!enabled) return null;

    final rawClips = raw['clips'];
    if (rawClips is! Map<Object?, Object?> || rawClips.isEmpty) return null;

    String canonicalRoot;
    try {
      canonicalRoot = await Directory(packRootDir).resolveSymbolicLinks();
    } catch (_) {
      return null;
    }

    String baseAssetsDir = canonicalRoot;
    final rawAssetsDir = raw['assetsDir'];
    if (rawAssetsDir is String && rawAssetsDir.trim().isNotEmpty) {
      final cleanDir = rawAssetsDir.trim();
      if (cleanDir != '.') {
        if (!isSafeRelativePath(cleanDir)) return null;
        final candidateDir = p.normalize(p.join(canonicalRoot, cleanDir));
        if (!p.isWithin(canonicalRoot, candidateDir) &&
            !p.equals(canonicalRoot, candidateDir)) {
          return null;
        }
        try {
          final resolvedDir = await Directory(
            candidateDir,
          ).resolveSymbolicLinks();
          if (!p.isWithin(canonicalRoot, resolvedDir) &&
              !p.equals(canonicalRoot, resolvedDir)) {
            return null;
          }
          baseAssetsDir = resolvedDir;
        } catch (_) {
          return null;
        }
      }
    }

    final baseSizeDp = _parseBoundedDouble(
      raw['baseSizeDp'],
      fallback: 92.0,
      min: minBaseSizeDp,
      max: maxBaseSizeDp,
    );
    final composerAlignX = _parseBoundedDouble(
      raw['composerAlignX'],
      fallback: 0.84,
      min: 0.12,
      max: 0.92,
    );

    final resolvedClips = <PdaMascotSlot, PdaMascotClipSpec>{};
    for (final slot in PdaMascotSlot.values) {
      final entry = rawClips[slot.jsonKey];
      if (entry == null) continue;

      String? rawFile;
      var rimOverlapDp = 6.0;
      var topOverlapDp = 6.0;
      var scale = 1.0;

      if (entry is String) {
        rawFile = entry;
      } else if (entry is Map<Object?, Object?>) {
        final f = entry['file'];
        if (f is String) rawFile = f;
        rimOverlapDp = _parseBoundedDouble(
          entry['rimOverlapDp'],
          fallback: 6.0,
          min: 0.0,
          max: 24.0,
        );
        topOverlapDp = _parseBoundedDouble(
          entry['topOverlapDp'],
          fallback: 6.0,
          min: 0.0,
          max: 24.0,
        );
        scale = _parseBoundedDouble(
          entry['scale'],
          fallback: 1.0,
          min: 0.6,
          max: 1.5,
        );
      }

      if (rawFile == null || !isSafeRelativePath(rawFile)) continue;

      final candidatePath = p.normalize(p.join(baseAssetsDir, rawFile.trim()));
      if (!p.isWithin(canonicalRoot, candidatePath)) continue;

      try {
        final resolvedFilePath = await File(
          candidatePath,
        ).resolveSymbolicLinks();
        if (!p.isWithin(canonicalRoot, resolvedFilePath)) continue;

        final stat = await FileStat.stat(resolvedFilePath);
        if (stat.type != FileSystemEntityType.file ||
            stat.size <= 0 ||
            stat.size > maxClipBytes) {
          continue;
        }

        final header = await _readHeaderBytes(File(resolvedFilePath));
        if (header == null || !hasSupportedImageHeader(header)) {
          continue;
        }

        resolvedClips[slot] = PdaMascotClipSpec(
          slot: slot,
          resolvedPath: resolvedFilePath,
          fileLength: stat.size,
          modifiedEpochMs: stat.modified.millisecondsSinceEpoch,
          rimOverlapDp: rimOverlapDp,
          topOverlapDp: topOverlapDp,
          scale: scale,
        );
      } catch (_) {
        // Ignore missing, unreadable, or dangling symlink clips.
      }
    }

    if (resolvedClips.isEmpty) return null;

    return PdaMascotPackConfig(
      enabled: true,
      baseSizeDp: baseSizeDp,
      composerAlignX: composerAlignX,
      clips: Map<PdaMascotSlot, PdaMascotClipSpec>.unmodifiable(resolvedClips),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaMascotPackConfig) return false;
    return enabled == other.enabled &&
        baseSizeDp == other.baseSizeDp &&
        composerAlignX == other.composerAlignX &&
        mapEquals(clips, other.clips);
  }

  @override
  int get hashCode => Object.hash(
    enabled,
    baseSizeDp,
    composerAlignX,
    Object.hashAllUnordered(
      clips.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// Immutable event emitted by `PdaController` when global `uiMode` transitions
/// between `'room'` and `'studio'`, allowing physics-coupled UI actors (such as
/// a top curtain actor) to react without polling.
@immutable
final class PdaUiModeTransitionCue {
  const PdaUiModeTransitionCue({
    required this.epoch,
    required this.targetMode,
    required this.triggeredByMcp,
  });

  final int epoch;
  final String targetMode;
  final bool triggeredByMcp;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaUiModeTransitionCue) return false;
    return epoch == other.epoch &&
        targetMode == other.targetMode &&
        triggeredByMcp == other.triggeredByMcp;
  }

  @override
  int get hashCode => Object.hash(epoch, targetMode, triggeredByMcp);
}
