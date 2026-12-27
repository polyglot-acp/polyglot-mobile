import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../knowledge/session_curation_sheet.dart';
import 'aerospace_controls.dart';
import 'aerospace_sheet.dart';

/// Displays a clean rename dialog and returns the submitted title (or `null` if
/// cancelled).
Future<String?> showRenameSessionDialog(
  BuildContext context, {
  required String currentTitle,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _RenameSessionDialog(initialTitle: currentTitle),
  );
}

final class _RenameSessionDialog extends StatefulWidget {
  const _RenameSessionDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameSessionDialog> createState() => _RenameSessionDialogState();
}

final class _RenameSessionDialogState extends State<_RenameSessionDialog> {
  late final TextEditingController _textController;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _textController.text.trim();
    if (trimmed.isNotEmpty) {
      Navigator.of(context).pop(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      backgroundColor: c.bgElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.borderSubtle),
      ),
      title: Text(
        'Rename Session',
        style: PolyglotTypography.uiLabel(
          c.textPrimary,
          size: 16,
          weight: FontWeight.w600,
        ),
      ),
      content: TextField(
        key: const ValueKey<String>('rename-session-input'),
        controller: _textController,
        autofocus: true,
        textInputAction: TextInputAction.done,
        style: PolyglotTypography.body(c.textPrimary, size: 14),
        decoration: InputDecoration(
          hintText: 'Session title',
          hintStyle: PolyglotTypography.body(c.textMuted, size: 14),
          filled: true,
          fillColor: c.bgSubtle,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: c.borderSubtle),
          ),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('rename-session-confirm'),
          onPressed: _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Displays a confirmation dialog before permanently deleting a session.
Future<bool> showDeleteSessionConfirmDialog(
  BuildContext context, {
  required String sessionTitle,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) {
      final c = dialogCtx.colors;
      return AlertDialog(
        backgroundColor: c.bgElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.borderSubtle),
        ),
        title: Text(
          'Delete Session?',
          style: PolyglotTypography.uiLabel(
            c.textPrimary,
            size: 16,
            weight: FontWeight.w600,
          ),
        ),
        content: Text(
          'Permanently delete "$sessionTitle"? This cannot be undone.',
          style: PolyglotTypography.body(c.textSecondary, size: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey<String>('delete-session-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: c.statusDanger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}

/// Opens a clean Aerospace bottom sheet with Rename & Delete actions for a
/// Home session row.
Future<void> showHomeSessionActionsSheet(
  BuildContext context, {
  required PdaController controller,
  required HubNodeInfo node,
  required HubRemoteSession session,
  required String currentTitle,
}) async {
  final canManage = controller.canManageSession(node.nodeId);
  await showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: null,
    builder: (sheetCtx) {
      final c = sheetCtx.colors;
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AerospaceSheetHandle(),
              Text(
                currentTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  c.textPrimary,
                  size: 15,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                node.name,
                style: PolyglotTypography.uiLabel(c.textMuted, size: 12),
              ),
              const SizedBox(height: 14),
              _SheetActionTile(
                tileKey: const ValueKey<String>('home-session-action-organize'),
                icon: Icons.folder_outlined,
                label: 'Organize (Folder & Tags)',
                color: c.textPrimary,
                enabled: true,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(
                    showSessionCurationSheet(
                      context,
                      knowledgeService: controller.knowledgeService,
                      nodeId: node.nodeId,
                      sessionId: session.id,
                      sessionTitle: currentTitle,
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              _SheetActionTile(
                tileKey: const ValueKey<String>('home-session-action-rename'),
                icon: Icons.drive_file_rename_outline_rounded,
                label: 'Rename',
                color: c.textPrimary,
                enabled: canManage,
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  final nextTitle = await showRenameSessionDialog(
                    context,
                    currentTitle: currentTitle,
                  );
                  if (nextTitle == null || !context.mounted) return;
                  try {
                    await controller.renameSession(
                      nodeId: node.nodeId,
                      sessionId: session.id,
                      title: nextTitle,
                    );
                  } catch (err) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Rename failed: $err')),
                      );
                    }
                  }
                },
              ),
              const SizedBox(height: 8),
              _SheetActionTile(
                tileKey: const ValueKey<String>('home-session-action-pin'),
                icon: session.pinned
                    ? Icons.push_pin_outlined
                    : Icons.push_pin_rounded,
                label: session.pinned ? 'Unpin' : 'Pin',
                color: c.textPrimary,
                enabled: canManage,
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  try {
                    await controller.togglePinSession(
                      nodeId: node.nodeId,
                      sessionId: session.id,
                      pinned: !session.pinned,
                    );
                  } catch (err) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Pin update failed: $err')),
                      );
                    }
                  }
                },
              ),
              const SizedBox(height: 8),
              _SheetActionTile(
                tileKey: const ValueKey<String>('home-session-action-delete'),
                icon: Icons.delete_outline_rounded,
                label: 'Delete',
                color: c.statusDanger,
                enabled: canManage,
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  final confirmed = await showDeleteSessionConfirmDialog(
                    context,
                    sessionTitle: currentTitle,
                  );
                  if (!confirmed || !context.mounted) return;
                  try {
                    await controller.deleteSession(
                      nodeId: node.nodeId,
                      sessionId: session.id,
                    );
                  } catch (err) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Delete failed: $err')),
                      );
                    }
                  }
                },
              ),
              if (!canManage) ...[
                const SizedBox(height: 8),
                Text(
                  'Connect to ${node.name} to rename or delete this session.',
                  style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

final class _SheetActionTile extends StatelessWidget {
  const _SheetActionTile({
    this.tileKey,
    required this.icon,
    required this.label,
    required this.color,
    required this.enabled,
    required this.onTap,
  });

  final Key? tileKey;
  final IconData icon;
  final String label;
  final Color color;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = enabled ? color : c.textMuted.withValues(alpha: 0.5);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Material(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          key: tileKey,
          borderRadius: BorderRadius.circular(11),
          onTap: enabled ? onTap : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: fg),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: PolyglotTypography.uiLabel(
                        fg,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
