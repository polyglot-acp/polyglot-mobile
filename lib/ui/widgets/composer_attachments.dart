import 'dart:io' show File;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';

/// Picker source selected from the Solo Composer's 3-shard open-sky attachment
/// micro-constellation (`PHOTOS` · `CAMERA` · `FILES`).
enum PdaAttachmentSource { photos, camera, files }

/// Horizontal preview strip of staged composer attachments floating above the
/// Solo Composer as lightweight [SkyIslandSurface] thumbnail and file chips.
final class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.onRemove,
    this.onRetry,
  });

  final List<PdaPendingAttachment> attachments;
  final ValueChanged<String> onRemove;
  final ValueChanged<String>? onRetry;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 58,
      child: ListView.separated(
        key: const ValueKey<String>('composer-attachment-strip'),
        scrollDirection: Axis.horizontal,
        itemCount: attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = attachments[index];
          return item.isImage
              ? _ImageAttachmentChip(
                  item: item,
                  onRemove: () => onRemove(item.id),
                  onRetry: item.isFailed && onRetry != null
                      ? () => onRetry!(item.id)
                      : null,
                )
              : _FileAttachmentChip(
                  item: item,
                  onRemove: () => onRemove(item.id),
                  onRetry: item.isFailed && onRetry != null
                      ? () => onRetry!(item.id)
                      : null,
                );
        },
      ),
    );
  }
}

final class _ImageAttachmentChip extends StatelessWidget {
  const _ImageAttachmentChip({
    required this.item,
    required this.onRemove,
    this.onRetry,
  });

  final PdaPendingAttachment item;
  final VoidCallback onRemove;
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

    return SizedBox(
      width: 56,
      height: 56,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: onRetry,
              child: SkyIslandSurface(
                altitude: SkyIslandAltitude.anchoredChrome,
                radius: SkyIslandTokens.composerChipRadius,
                accentColor: item.isFailed
                    ? palette.dangerAccent
                    : palette.studioAccent,
                rimStrength: item.isFailed
                    ? SkyIslandTokens.rimStrengthActive
                    : SkyIslandTokens.rimStrengthResting,
                opacity: SkyIslandTokens.translucentChromeOpacity(
                  palette.brightness,
                  active: item.isFailed || item.isUploading,
                ),
                showUndersideLip: false,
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
                            size: 20,
                            color: palette.inkMuted,
                          ),
                        ),
                      )
                    else
                      Center(
                        child: Icon(
                          Icons.image_outlined,
                          size: 20,
                          color: palette.inkMuted,
                        ),
                      ),
                    if (item.isUploading)
                      Container(
                        color: colors.bgCanvas.withValues(alpha: 0.72),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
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
                            const SizedBox(height: 2),
                            Text(
                              '${item.uploadProgress}%',
                              style: SkyIslandTokens.monoStyle(
                                palette.inkPrimary,
                                size: SkyIslandTokens.textMicro,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (item.isFailed)
                      Container(
                        key: ValueKey<String>('retry-attachment-${item.id}'),
                        color: palette.dangerAccent.withValues(alpha: 0.78),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.refresh_rounded,
                              size: 16,
                              color: colors.accentOnPrimary,
                            ),
                            Text(
                              'Retry',
                              style: SkyIslandTokens.monoStyle(
                                colors.accentOnPrimary,
                                size: SkyIslandTokens.textMicro,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: GestureDetector(
              key: ValueKey<String>('remove-attachment-${item.id}'),
              onTap: onRemove,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: palette.surfaceBase.withValues(alpha: 0.88),
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.hairline),
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 12,
                  color: palette.inkPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _FileAttachmentChip extends StatelessWidget {
  const _FileAttachmentChip({
    required this.item,
    required this.onRemove,
    this.onRetry,
  });

  final PdaPendingAttachment item;
  final VoidCallback onRemove;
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
        padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
        showUndersideLip: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 206),
          child: Row(
            mainAxisSize: MainAxisSize.min,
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
              Flexible(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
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
              const SizedBox(width: 4),
              GestureDetector(
                key: ValueKey<String>('remove-attachment-${item.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: palette.inkMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
