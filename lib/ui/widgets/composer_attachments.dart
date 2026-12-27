import 'dart:io' show File;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tear_off_chip.dart';
import '../sky_islands/sky_island_tokens.dart';

/// Picker source selected from the Solo Composer's 3-shard open-sky attachment
/// micro-constellation (`PHOTOS` · `CAMERA` · `FILES`).
enum PdaAttachmentSource { photos, camera, files }

/// Vertically stacked preview tray of staged composer attachments floating
/// above the Solo Composer as full-width [SkyIslandSurface] thumbnail and file
/// chips with orthogonal horizontal tear-off dismiss.
final class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.onRemove,
    this.onRetry,
    this.scrollable = true,
  });

  final List<PdaPendingAttachment> attachments;
  final ValueChanged<String> onRemove;
  final ValueChanged<String>? onRetry;

  /// When `true` (standalone usage), caps height to half viewport (`<= 45%`)
  /// inside a vertically scrollable viewport. Set `false` when hosted inside
  /// a parent vertically scrollable pre-composer tray.
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    final stack = Column(
      key: const ValueKey<String>('composer-attachment-strip'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < attachments.length; i++) ...[
          if (i > 0) const SizedBox(height: SkyIslandTokens.spaceXs),
          _buildAttachmentChip(attachments[i]),
        ],
      ],
    );
    if (!scrollable) return stack;
    final maxHeight = SkyIslandTokens.preComposerTrayMaxHeightFor(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SkyIslandVerticalTearOffClip(
        child: SingleChildScrollView(
          key: const ValueKey<String>('composer-attachment-strip-scroll'),
          clipBehavior: Clip.none,
          child: stack,
        ),
      ),
    );
  }

  Widget _buildAttachmentChip(PdaPendingAttachment item) {
    final chip = item.isImage
        ? _ImageAttachmentChip(
            item: item,
            onRetry: item.isFailed && onRetry != null
                ? () => onRetry!(item.id)
                : null,
          )
        : _FileAttachmentChip(
            item: item,
            onRetry: item.isFailed && onRetry != null
                ? () => onRetry!(item.id)
                : null,
          );
    return SkyIslandTearOffChip(
      key: ValueKey<String>('tear-off-attachment-${item.id}'),
      onDismiss: () => onRemove(item.id),
      dismissSemanticLabel: 'Remove attachment ${item.displayName}',
      allowVerticalScrollCoexistence: true,
      borderRadius: SkyIslandTokens.composerChipRadius,
      child: chip,
    );
  }
}

final class _ImageAttachmentChip extends StatelessWidget {
  const _ImageAttachmentChip({
    required this.item,
    this.onRetry,
  });

  final PdaPendingAttachment item;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final colors = context.colors;
    File? localFile;
    final trimmedPath = item.localPath.trim();
    if (!kIsWeb && trimmedPath.isNotEmpty) {
      localFile = File(trimmedPath);
    }

    final accent = item.isFailed ? palette.dangerAccent : palette.studioAccent;
    final metaLine = item.isUploading
        ? 'Uploading ${item.uploadProgress}%'
        : item.isFailed
        ? 'Failed · Tap to retry'
        : (item.sizeLabel.isNotEmpty ? item.sizeLabel : 'Image');

    return GestureDetector(
      key: item.isFailed
          ? ValueKey<String>('retry-attachment-${item.id}')
          : null,
      behavior: HitTestBehavior.opaque,
      onTap: onRetry,
      child: SkyIslandSurface(
        altitude: SkyIslandAltitude.anchoredChrome,
        radius: SkyIslandTokens.composerChipRadius,
        accentColor: accent,
        rimStrength: item.isFailed
            ? SkyIslandTokens.rimStrengthActive
            : SkyIslandTokens.rimStrengthResting,
        opacity: SkyIslandTokens.translucentChromeOpacity(
          palette.brightness,
          active: item.isFailed || item.isUploading,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        showUndersideLip: false,
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: SizedBox(
                width: 34,
                height: 34,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (localFile != null)
                      Image.file(
                        localFile,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            Icons.image_outlined,
                            size: 16,
                            color: palette.inkMuted,
                          ),
                        ),
                      )
                    else
                      ColoredBox(
                        color: accent.withValues(
                          alpha: SkyIslandTokens.alphaLightTint,
                        ),
                        child: Center(
                          child: Icon(
                            Icons.image_outlined,
                            size: 16,
                            color: accent,
                          ),
                        ),
                      ),
                    if (item.isUploading)
                      Container(
                        color: colors.bgCanvas.withValues(alpha: 0.72),
                        alignment: Alignment.center,
                        child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            value: item.uploadProgress > 0
                                ? (item.uploadProgress / 100.0).clamp(
                                    0.05,
                                    1.0,
                                  )
                                : null,
                            strokeWidth: 2,
                            color: palette.studioAccent,
                          ),
                        ),
                      ),
                    if (item.isFailed)
                      Container(
                        color: palette.dangerAccent.withValues(alpha: 0.78),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.refresh_rounded,
                          size: 15,
                          color: colors.accentOnPrimary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      palette.inkPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(
                      item.isFailed || item.isUploading
                          ? accent
                          : palette.inkMuted,
                      size: SkyIslandTokens.textCaption,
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

final class _FileAttachmentChip extends StatelessWidget {
  const _FileAttachmentChip({
    required this.item,
    this.onRetry,
  });

  final PdaPendingAttachment item;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = item.isFailed ? palette.dangerAccent : palette.studioAccent;
    final metaLine = item.isUploading
        ? 'Uploading ${item.uploadProgress}%'
        : item.isFailed
        ? 'Failed · Tap to retry'
        : (item.sizeLabel.isNotEmpty ? item.sizeLabel : 'File');

    return GestureDetector(
      key: item.isFailed
          ? ValueKey<String>('retry-attachment-${item.id}')
          : null,
      onTap: onRetry,
      child: SkyIslandSurface(
        altitude: SkyIslandAltitude.anchoredChrome,
        radius: SkyIslandTokens.composerChipRadius,
        accentColor: accent,
        rimStrength: item.isFailed
            ? SkyIslandTokens.rimStrengthActive
            : SkyIslandTokens.rimStrengthResting,
        opacity: SkyIslandTokens.translucentChromeOpacity(
          palette.brightness,
          active: item.isFailed || item.isUploading,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        showUndersideLip: false,
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: SkyIslandTokens.alphaLightTint),
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: item.isUploading
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        value: item.uploadProgress > 0
                            ? (item.uploadProgress / 100.0).clamp(0.05, 1.0)
                            : null,
                        strokeWidth: 2,
                        color: accent,
                      ),
                    )
                  : Icon(
                      item.isFailed
                          ? Icons.refresh_rounded
                          : Icons.description_outlined,
                      size: 15,
                      color: accent,
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      palette.inkPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(
                      item.isFailed || item.isUploading
                          ? accent
                          : palette.inkMuted,
                      size: SkyIslandTokens.textCaption,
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
