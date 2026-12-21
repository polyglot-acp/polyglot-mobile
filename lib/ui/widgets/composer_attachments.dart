import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';

/// Picker source chosen from the mobile composer attachment sheet.
enum PdaAttachmentSource { photos, camera, files }

/// Displays an Aerospace bottom sheet letting the user pick gallery photos,
/// capture a camera photo, or browse device files.
Future<PdaAttachmentSource?> showAttachmentSourceSheet(
  BuildContext context, {
  required bool isLocal,
}) {
  final colors = context.colors;
  return showModalBottomSheet<PdaAttachmentSource>(
    context: context,
    backgroundColor: colors.bgElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (sheetContext) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: colors.borderStrong,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              Text(
                'Attach to Prompt',
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 14,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                isLocal
                    ? 'Files are staged into this session workspace for on-device agents.'
                    : 'Images upload directly; UTF-8 code, logs, JSON & Markdown (≤ 256 KB) attach as text.',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                ),
              ),
              const SizedBox(height: 12),
              _AttachmentSourceTile(
                key: const ValueKey<String>('attach-source-photos'),
                icon: Icons.photo_library_outlined,
                title: 'Photos',
                subtitle: 'Select one or more images from gallery',
                onTap: () =>
                    Navigator.of(sheetContext).pop(PdaAttachmentSource.photos),
              ),
              const SizedBox(height: 8),
              _AttachmentSourceTile(
                key: const ValueKey<String>('attach-source-camera'),
                icon: Icons.photo_camera_outlined,
                title: 'Take Photo',
                subtitle: 'Capture a photo with system camera',
                onTap: () =>
                    Navigator.of(sheetContext).pop(PdaAttachmentSource.camera),
              ),
              const SizedBox(height: 8),
              _AttachmentSourceTile(
                key: const ValueKey<String>('attach-source-files'),
                icon: Icons.insert_drive_file_outlined,
                title: 'Files',
                subtitle: isLocal
                    ? 'Attach documents, code, or data files (≤ 12 MB)'
                    : 'Attach UTF-8 text, code, logs, or JSON (≤ 256 KB)',
                onTap: () =>
                    Navigator.of(sheetContext).pop(PdaAttachmentSource.files),
              ),
            ],
          ),
        ),
      );
    },
  );
}

final class _AttachmentSourceTile extends StatelessWidget {
  const _AttachmentSourceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: colors.bgSubtle,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 19, color: colors.accentPrimary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Horizontal preview strip of staged composer attachments with image
/// thumbnails, file badges, and one-tap removal.
final class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.isLocal,
    required this.onRemove,
  });

  final List<PdaPendingAttachment> attachments;
  final bool isLocal;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 62,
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
                )
              : _FileAttachmentChip(
                  item: item,
                  supported: item.supportsTarget(isLocal: isLocal),
                  onRemove: () => onRemove(item.id),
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
  });

  final PdaPendingAttachment item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bytes = item.previewBytes;
    return SizedBox(
      width: 60,
      height: 60,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                decoration: BoxDecoration(
                  color: colors.bgSubtle,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.borderStrong),
                ),
                child: bytes != null
                    ? Image.memory(
                        bytes,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            Icons.image_outlined,
                            size: 22,
                            color: colors.textMuted,
                          ),
                        ),
                      )
                    : Center(
                        child: Icon(
                          Icons.image_outlined,
                          size: 22,
                          color: colors.textMuted,
                        ),
                      ),
              ),
            ),
          ),
          Positioned(
            top: 3,
            right: 3,
            child: GestureDetector(
              key: ValueKey<String>('remove-attachment-${item.id}'),
              onTap: onRemove,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: colors.bgCanvas.withValues(alpha: 0.88),
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.borderStrong),
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 13,
                  color: colors.textPrimary,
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
    required this.supported,
    required this.onRemove,
  });

  final PdaPendingAttachment item;
  final bool supported;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final borderColor = supported
        ? colors.borderStrong
        : colors.statusDanger.withValues(alpha: 0.7);
    final iconColor = supported ? colors.accentPrimary : colors.statusDanger;
    final metaLine = supported
        ? (item.sizeLabel.isNotEmpty ? item.sizeLabel : 'File')
        : 'Local only';

    return Container(
      constraints: const BoxConstraints(maxWidth: 196),
      padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: supported
                  ? colors.bgAccentSubtle
                  : colors.statusDanger.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              supported
                  ? Icons.description_outlined
                  : Icons.warning_amber_rounded,
              size: 16,
              color: iconColor,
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
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  metaLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    supported ? colors.textMuted : colors.statusDanger,
                    size: 9.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            key: ValueKey<String>('remove-attachment-${item.id}'),
            borderRadius: BorderRadius.circular(999),
            onTap: onRemove,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: colors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
