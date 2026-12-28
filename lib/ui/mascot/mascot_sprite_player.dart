import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../state/pda_mascot_models.dart';

/// Crisp local Animated WebP / GIF / PNG renderer for a sandbox-verified
/// [PdaMascotClipSpec].
///
/// - Evicts stale cached frames automatically when a clip file's metadata
///   changes on `room_pack.json` hot-reload, and releases tracked providers on
///   [dispose].
/// - Respects [MediaQuery.disableAnimationsOf] (renders nothing when reduced
///   motion is active).
/// - Isolated inside a [RepaintBoundary] so 24fps sprite frames never trigger
///   ancestor chat timeline repaints.
final class MascotSpritePlayer extends StatefulWidget {
  const MascotSpritePlayer({
    super.key,
    required this.clip,
    required this.size,
  });

  final PdaMascotClipSpec clip;
  final double size;

  @override
  State<MascotSpritePlayer> createState() => _MascotSpritePlayerState();
}

final class _MascotSpritePlayerState extends State<MascotSpritePlayer> {
  final Map<String, ({FileImage provider, int length, int modifiedMs})>
  _trackedProviders =
      <String, ({FileImage provider, int length, int modifiedMs})>{};
  late FileImage _activeProvider;

  @override
  void initState() {
    super.initState();
    _activeProvider = _resolveProvider(widget.clip);
  }

  @override
  void didUpdateWidget(covariant MascotSpritePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clip != widget.clip) {
      _activeProvider = _resolveProvider(widget.clip);
    }
  }

  FileImage _resolveProvider(PdaMascotClipSpec clip) {
    final existing = _trackedProviders[clip.resolvedPath];
    if (existing != null) {
      if (existing.length == clip.fileLength &&
          existing.modifiedMs == clip.modifiedEpochMs) {
        return existing.provider;
      }
      PaintingBinding.instance.imageCache.evict(existing.provider);
    }
    final next = FileImage(File(clip.resolvedPath));
    _trackedProviders[clip.resolvedPath] = (
      provider: next,
      length: clip.fileLength,
      modifiedMs: clip.modifiedEpochMs,
    );
    return next;
  }

  @override
  void dispose() {
    final cache = PaintingBinding.instance.imageCache;
    for (final entry in _trackedProviders.values) {
      cache.evict(entry.provider);
    }
    _trackedProviders.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return const SizedBox.shrink();
    }
    return RepaintBoundary(
      child: Image(
        key: ValueKey<String>(
          'mascot-sprite-${widget.clip.slot.jsonKey}-'
          '${widget.clip.modifiedEpochMs}-${widget.clip.fileLength}',
        ),
        image: _activeProvider,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }
}
