import 'dart:async';
import 'dart:io' show File;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_remote_media_cache.dart';
import 'inline_image_lightbox.dart';
import 'room_style.dart';

/// Default thumbnail width requested from remote nodes for static transcript
/// images. Animated GIFs bypass downscaling automatically inside
/// [PdaRemoteMediaCache].
const int kRemoteMediaThumbMaxWidth = 720;

/// Context required to stream and cache media assets from a remote Relay Hub
/// node for a specific session workspace.
@immutable
final class PdaRemoteMediaContext {
  const PdaRemoteMediaContext({
    required this.nodeId,
    required this.cache,
    this.workspacePath,
  });

  /// Target remote Relay Hub node identifier.
  final String nodeId;

  /// Optional session workspace directory used to resolve relative image paths.
  final String? workspacePath;

  /// Bounded on-device remote media loader and SHA-256 LRU disk cache.
  final PdaRemoteMediaCache cache;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PdaRemoteMediaContext &&
          other.nodeId == nodeId &&
          other.workspacePath == workspacePath &&
          identical(other.cache, cache);

  @override
  int get hashCode => Object.hash(nodeId, workspacePath, identityHashCode(cache));
}

/// Renders an inline Markdown image from a remote node using HTTP binary
/// streaming and [PdaRemoteMediaCache].
///
/// Fetching starts lazily only when the widget mounts inside the visible
/// viewport, decodes static thumbnails with `cacheWidth: 720` (while keeping
/// animated GIFs unresized so native animation plays smoothly), and opens
/// [InlineImageLightbox] at full resolution when tapped.
final class InlineRemoteImageCard extends StatefulWidget {
  const InlineRemoteImageCard({
    super.key,
    required this.remotePath,
    required this.remoteContext,
    this.alt = '',
    this.roomStyle,
    this.isRoomMode = false,
  });

  /// Remote absolute or workspace-relative path of the image asset.
  final String remotePath;

  /// Remote node context and media cache used to stream bytes.
  final PdaRemoteMediaContext remoteContext;

  /// Optional Markdown alt text shown below the image and inside the lightbox.
  final String alt;

  /// Resolved Room Mode editorial tokens when [isRoomMode] is true.
  final RoomStyle? roomStyle;

  /// Whether Room Mode styling is active.
  final bool isRoomMode;

  @override
  State<InlineRemoteImageCard> createState() => _InlineRemoteImageCardState();
}

final class _InlineRemoteImageCardState extends State<InlineRemoteImageCard> {
  PdaCachedRemoteMedia? _media;
  Object? _error;
  bool _loading = true;
  bool _decodeFailed = false;
  int _loadEpoch = 0;
  int _imageRevision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant InlineRemoteImageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.remoteContext != widget.remoteContext) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _decodeFailed = false;
      });
    }
    try {
      final cache = widget.remoteContext.cache;
      final media = await cache.fetch(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = media;
        _loading = false;
        _error = null;
      });
      if (cache.needsRevalidation(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      )) {
        unawaited(_revalidateInBackground(epoch));
      }
    } catch (err) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = null;
        _loading = false;
        _error = err;
      });
    }
  }

  Future<void> _revalidateInBackground(int epoch) async {
    try {
      final updated = await widget.remoteContext.cache.revalidate(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      );
      if (updated == null || !mounted || epoch != _loadEpoch) return;
      await _evictImageProvider(
        updated.file,
        cacheWidth: updated.isAnimatedGif ? null : kRemoteMediaThumbMaxWidth,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = updated;
        _decodeFailed = false;
        _imageRevision++;
      });
    } catch (_) {
      // Background stale-while-revalidate failure keeps the cached bytes visible.
    }
  }

  Future<File> _loadFullResolution() async {
    final cache = widget.remoteContext.cache;
    final hadFullOnDisk = await cache.hasCachedFile(
      nodeId: widget.remoteContext.nodeId,
      path: widget.remotePath,
      workspacePath: widget.remoteContext.workspacePath,
      maxWidth: null,
    );
    final full = await cache.fetch(
      nodeId: widget.remoteContext.nodeId,
      path: widget.remotePath,
      workspacePath: widget.remoteContext.workspacePath,
      maxWidth: null,
    );
    if (!hadFullOnDisk) {
      return full.file;
    }
    try {
      final updated = await cache.revalidate(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: null,
      );
      if (updated != null) {
        await _evictImageProvider(updated.file);
        return updated.file;
      }
    } catch (_) {
      // Fall back cleanly to the cached full-resolution file if offline.
    }
    return full.file;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final cardBg = widget.isRoomMode ? style.cardBg : colors.bgSubtle;
    final borderColor = widget.isRoomMode
        ? style.hairlineColor
        : colors.borderSubtle;
    final mutedColor = widget.isRoomMode ? style.inkMuted : colors.textMuted;
    final accentColor = widget.isRoomMode
        ? style.accentWarm
        : colors.accentPrimary;
    final radius = widget.isRoomMode ? style.cardRadius : 12.0;

    final trimmedAlt = widget.alt.trim();
    final fallbackLabel = trimmedAlt.isNotEmpty
        ? trimmedAlt
        : _basenameOfRemotePath(widget.remotePath);

    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Container(
          key: ValueKey<String>(
            'inline-remote-image-loading-${widget.remotePath}',
          ),
          constraints: const BoxConstraints(
            minHeight: 84,
            minWidth: 160,
            maxWidth: 320,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: accentColor,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  fallbackLabel.isNotEmpty ? fallbackLabel : 'Loading image…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(mutedColor, size: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final media = _media;
    if (_error != null || media == null || _decodeFailed) {
      return _buildErrorCard(
        cardBg: cardBg,
        borderColor: borderColor,
        mutedColor: mutedColor,
        accentColor: accentColor,
        radius: radius,
        label: fallbackLabel,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            image: true,
            button: true,
            label: trimmedAlt.isNotEmpty
                ? '$trimmedAlt, tap to view full screen'
                : 'Remote image, tap to view full screen',
            child: GestureDetector(
              key: ValueKey<String>('inline-remote-image-${widget.remotePath}'),
              onTap: () {
                if (_decodeFailed) return;
                showInlineImageLightbox(
                  context,
                  file: media.file,
                  alt: trimmedAlt,
                  fullResLoader: _loadFullResolution,
                );
              },
              child: Container(
                constraints: const BoxConstraints(
                  maxHeight: 280,
                  maxWidth: 520,
                ),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: borderColor),
                ),
                clipBehavior: Clip.antiAlias,
                child: Image.file(
                  media.file,
                  key: ValueKey<String>(
                    'inline-remote-img-pixels-${widget.remotePath}-$_imageRevision',
                  ),
                  cacheWidth: media.isAnimatedGif
                      ? null
                      : kRemoteMediaThumbMaxWidth,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && !_decodeFailed) {
                        setState(() => _decodeFailed = true);
                      }
                    });
                    return _buildErrorInner(
                      mutedColor: mutedColor,
                      accentColor: accentColor,
                      label: fallbackLabel,
                    );
                  },
                ),
              ),
            ),
          ),
          if (trimmedAlt.isNotEmpty && trimmedAlt != widget.remotePath)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 2),
              child: Text(
                trimmedAlt,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(mutedColor, size: 11.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorCard({
    required Color cardBg,
    required Color borderColor,
    required Color mutedColor,
    required Color accentColor,
    required double radius,
    required String label,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Semantics(
        button: true,
        label: 'Failed to load remote image, tap to retry',
        child: GestureDetector(
          key: ValueKey<String>(
            'inline-remote-image-error-${widget.remotePath}',
          ),
          onTap: () => unawaited(_load()),
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: borderColor),
            ),
            child: _buildErrorInner(
              mutedColor: mutedColor,
              accentColor: accentColor,
              label: label,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorInner({
    required Color mutedColor,
    required Color accentColor,
    required String label,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 17, color: mutedColor),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label.isNotEmpty ? label : 'Image unavailable',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(mutedColor, size: 12),
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.refresh_rounded, size: 15, color: accentColor),
          const SizedBox(width: 3),
          Text(
            'Retry',
            style: PolyglotTypography.uiLabel(
              accentColor,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact attachment chip for a remote image attachment inside a transcript
/// prompt card.
///
/// Streams a memory-safe thumbnail via [PdaRemoteMediaCache] and opens
/// [InlineImageLightbox] at full resolution on tap, or retries loading when
/// tapped in an error state.
final class RemoteAttachmentImageBadge extends StatefulWidget {
  const RemoteAttachmentImageBadge({
    super.key,
    required this.attachment,
    required this.remotePath,
    required this.remoteContext,
    this.isRoomMode = false,
    this.roomStyle,
  });

  /// Attachment metadata displayed on the badge.
  final PdaEntryAttachmentSummary attachment;

  /// Resolved remote path for the image attachment.
  final String remotePath;

  /// Remote node context and cache used to stream the attachment.
  final PdaRemoteMediaContext remoteContext;

  /// Whether Room Mode styling is active.
  final bool isRoomMode;

  /// Resolved Room Mode tokens when [isRoomMode] is true.
  final RoomStyle? roomStyle;

  @override
  State<RemoteAttachmentImageBadge> createState() =>
      _RemoteAttachmentImageBadgeState();
}

final class _RemoteAttachmentImageBadgeState
    extends State<RemoteAttachmentImageBadge> {
  PdaCachedRemoteMedia? _media;
  bool _loading = true;
  bool _failed = false;
  int _loadEpoch = 0;
  int _imageRevision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant RemoteAttachmentImageBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.remoteContext != widget.remoteContext) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    if (mounted) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final cache = widget.remoteContext.cache;
      final media = await cache.fetch(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = media;
        _loading = false;
        _failed = false;
      });
      if (cache.needsRevalidation(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      )) {
        unawaited(_revalidateInBackground(epoch));
      }
    } catch (_) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = null;
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _revalidateInBackground(int epoch) async {
    try {
      final updated = await widget.remoteContext.cache.revalidate(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: kRemoteMediaThumbMaxWidth,
      );
      if (updated == null || !mounted || epoch != _loadEpoch) return;
      await _evictImageProvider(
        updated.file,
        cacheWidth: updated.isAnimatedGif ? null : 160,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _media = updated;
        _failed = false;
        _imageRevision++;
      });
    } catch (_) {
      // Background stale-while-revalidate failure keeps cached thumbnail visible.
    }
  }

  Future<File> _loadFullResolution() async {
    final cache = widget.remoteContext.cache;
    final hadFullOnDisk = await cache.hasCachedFile(
      nodeId: widget.remoteContext.nodeId,
      path: widget.remotePath,
      workspacePath: widget.remoteContext.workspacePath,
      maxWidth: null,
    );
    final full = await cache.fetch(
      nodeId: widget.remoteContext.nodeId,
      path: widget.remotePath,
      workspacePath: widget.remoteContext.workspacePath,
      maxWidth: null,
    );
    if (!hadFullOnDisk) {
      return full.file;
    }
    try {
      final updated = await cache.revalidate(
        nodeId: widget.remoteContext.nodeId,
        path: widget.remotePath,
        workspacePath: widget.remoteContext.workspacePath,
        maxWidth: null,
      );
      if (updated != null) {
        await _evictImageProvider(updated.file);
        return updated.file;
      }
    } catch (_) {
      // Keep cached full-resolution file when offline.
    }
    return full.file;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final isRoomMode = widget.isRoomMode;
    final accentColor = isRoomMode ? style.accentWarm : colors.accentPrimary;
    final primaryText = isRoomMode ? style.inkPrimary : colors.textPrimary;
    final mutedText = isRoomMode ? style.inkMuted : colors.textMuted;
    final media = _media;

    return GestureDetector(
      key: ValueKey<String>('remote-attachment-image-${widget.remotePath}'),
      onTap: () {
        if (media != null && !_failed) {
          showInlineImageLightbox(
            context,
            file: media.file,
            alt: widget.attachment.displayName,
            fullResLoader: _loadFullResolution,
          );
        } else if (_failed) {
          unawaited(_load());
        }
      },
      child: Container(
        constraints: const BoxConstraints(maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(
          color: isRoomMode ? style.cardBg : colors.bgSubtle,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: isRoomMode ? style.hairlineColor : colors.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (media != null && !_failed)
              ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: Image.file(
                  media.file,
                  key: ValueKey<String>(
                    'remote-att-img-pixels-${widget.remotePath}-$_imageRevision',
                  ),
                  width: 28,
                  height: 28,
                  cacheWidth: media.isAnimatedGif ? null : 160,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => Icon(
                    Icons.broken_image_outlined,
                    size: 16,
                    color: mutedText,
                  ),
                ),
              )
            else if (_loading)
              SizedBox(
                width: 28,
                height: 28,
                child: Center(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: accentColor,
                    ),
                  ),
                ),
              )
            else
              Icon(
                Icons.refresh_rounded,
                size: 16,
                color: accentColor,
              ),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.attachment.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      primaryText,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                  if (_failed)
                    Text(
                      'Tap to retry',
                      style: PolyglotTypography.monoBadge(
                        accentColor,
                        size: 9.5,
                      ),
                    )
                  else if (widget.attachment.sizeLabel != null &&
                      widget.attachment.sizeLabel!.isNotEmpty)
                    Text(
                      widget.attachment.sizeLabel!,
                      style: PolyglotTypography.monoBadge(
                        mutedText,
                        size: 9.5,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _basenameOfRemotePath(String rawPath) {
  final normalized = rawPath.replaceAll('\\', '/');
  return p.posix.basename(normalized);
}

Future<void> _evictImageProvider(File file, {int? cacheWidth}) async {
  final fileProvider = FileImage(file);
  await fileProvider.evict();
  if (cacheWidth != null) {
    await ResizeImage(fileProvider, width: cacheWidth).evict();
  }
}
