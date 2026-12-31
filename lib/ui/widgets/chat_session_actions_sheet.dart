import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../knowledge/session_curation_sheet.dart';
import 'aerospace_controls.dart';
import 'aerospace_sheet.dart';
import 'session_action_dialogs.dart';

/// Formats a session transcript into clean Markdown suitable for clipboard
/// export and sharing.
String formatTranscriptAsMarkdown({
  required String title,
  required List<HubRemoteTranscriptEntry> entries,
  String? nodeName,
  String? modelLabel,
  String? workspacePath,
}) {
  final buf = StringBuffer()..writeln('# $title');
  final meta = <String>[
    if (nodeName != null && nodeName.trim().isNotEmpty)
      'Device: ${nodeName.trim()}',
    if (modelLabel != null && modelLabel.trim().isNotEmpty)
      'Model: ${modelLabel.trim()}',
    if (workspacePath != null && workspacePath.trim().isNotEmpty)
      'Workspace: ${workspacePath.trim()}',
  ];
  if (meta.isNotEmpty) {
    buf
      ..writeln()
      ..writeln('> ${meta.join(' · ')}');
  }

  for (final entry in entries) {
    if (entry.turnMeta?.isHost == true) continue;
    switch (entry.type) {
      case 'user_prompt':
      case 'user':
        final text = entry.text.trim();
        if (text.isEmpty) continue;
        buf
          ..writeln()
          ..writeln('## User')
          ..writeln()
          ..writeln(text);
      case 'agent_message':
      case 'assistant_message':
      case 'assistant':
        final text = entry.text.trim();
        if (text.isEmpty) continue;
        buf
          ..writeln()
          ..writeln('## Assistant')
          ..writeln()
          ..writeln(text);
      case 'tool_call':
        final label = formatToolStepLabel(entry.title ?? '', kind: entry.kind);
        buf
          ..writeln()
          ..writeln('### Tool: $label');
        if (entry.command != null && entry.command!.trim().isNotEmpty) {
          buf
            ..writeln()
            ..writeln('```')
            ..writeln(entry.command!.trim())
            ..writeln('```');
        }
        if (entry.output != null && entry.output!.trim().isNotEmpty) {
          buf
            ..writeln()
            ..writeln('```')
            ..writeln(entry.output!.trim())
            ..writeln('```');
        }
      case 'local_shell':
      case 'shell_command':
        final cmd = (entry.command ?? entry.text).trim();
        if (cmd.isEmpty) continue;
        buf
          ..writeln()
          ..writeln('### Shell')
          ..writeln()
          ..writeln('```sh')
          ..writeln(cmd)
          ..writeln('```');
        if (entry.stdout.trim().isNotEmpty) {
          buf
            ..writeln()
            ..writeln('```')
            ..writeln(entry.stdout.trim())
            ..writeln('```');
        }
      case 'child_completion':
        final label = (entry.title != null && entry.title!.trim().isNotEmpty)
            ? entry.title!.trim()
            : entry.id;
        final status = (entry.status ?? 'completed').trim();
        final detail = (entry.error != null && entry.error!.trim().isNotEmpty)
            ? entry.error!.trim()
            : entry.text.trim();
        buf
          ..writeln()
          ..writeln('### Child session $status: $label');
        if (detail.isNotEmpty) {
          buf
            ..writeln()
            ..writeln(detail);
        }
      default:
        break;
    }
  }
  return buf.toString().trimRight();
}

/// Opens the Chat "Session Actions & Info" bottom sheet (ADR 0012 Wave 2B).
Future<void> showChatSessionActionsSheet(
  BuildContext context, {
  required PdaController controller,
  required String nodeId,
  required String sessionId,
  required String title,
  required String nodeName,
  required String workspacePath,
  required String? modelLabel,
  required int entryCount,
  required String statusLabel,
  required List<HubRemoteTranscriptEntry> entries,
  required Future<void> Function() onCompact,
  required VoidCallback onDeleted,
  List<HubRemoteConfigOption> advancedOptions = const <HubRemoteConfigOption>[],
  Future<void> Function(HubRemoteConfigOption opt, String value)?
  onApplyConfigOption,
}) async {
  final canManage = controller.canManageSession(nodeId);
  final cleanWorkspace = formatCrossPlatformWorkspaceName(workspacePath);
  final displayWorkspace = workspacePath.trim().isEmpty
      ? 'General (No workspace)'
      : (cleanWorkspace.isNotEmpty && cleanWorkspace != workspacePath.trim()
            ? '$cleanWorkspace · ${workspacePath.trim()}'
            : workspacePath.trim());

  await showAerospaceSheet<void>(
    context: context,
    builder: (sheetCtx) {
      final c = sheetCtx.colors;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AerospaceSheetHandle(),
              Text(
                'Session Actions & Info',
                style: PolyglotTypography.displayTitle(c.textPrimary),
              ),
              const SizedBox(height: 12),
              Container(
                key: const ValueKey<String>('chat-session-info-card'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.bgSubtle,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _MetaRow(label: 'Device', value: nodeName),
                    const SizedBox(height: 4),
                    _MetaRow(label: 'Workspace', value: displayWorkspace),
                    if (modelLabel != null && modelLabel.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      _MetaRow(label: 'Model', value: modelLabel.trim()),
                    ],
                    const SizedBox(height: 4),
                    _MetaRow(
                      label: 'Activity',
                      value: '$entryCount entries · $statusLabel',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-organize'),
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
                      nodeId: nodeId,
                      sessionId: sessionId,
                      sessionTitle: title,
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-distill-ai'),
                icon: Icons.auto_awesome_outlined,
                label: 'Distill knowledge with AI',
                color: c.accentPrimary,
                enabled: true,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(
                    controller
                        .dispatchHostDistillationTurn(
                          nodeId: nodeId,
                          sessionId: sessionId,
                          sessionTitle: title,
                        )
                        .then((_) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Queued AI knowledge distillation on this session.',
                              ),
                            ),
                          );
                        })
                        .catchError((Object err) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Knowledge distillation failed: $err',
                              ),
                            ),
                          );
                        }),
                  );
                },
              ),
              const SizedBox(height: 8),
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-rename'),
                icon: Icons.drive_file_rename_outline_rounded,
                label: 'Rename session',
                color: c.textPrimary,
                enabled: canManage,
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  final nextTitle = await showRenameSessionDialog(
                    context,
                    currentTitle: title,
                  );
                  if (nextTitle == null || !context.mounted) return;
                  try {
                    await controller.renameSession(
                      nodeId: nodeId,
                      sessionId: sessionId,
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
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-copy-transcript'),
                icon: Icons.copy_all_rounded,
                label: 'Copy transcript (Markdown)',
                color: c.textPrimary,
                enabled: true,
                onTap: () {
                  final md = formatTranscriptAsMarkdown(
                    title: title,
                    entries: entries,
                    nodeName: nodeName,
                    modelLabel: modelLabel,
                    workspacePath: workspacePath,
                  );
                  unawaited(Clipboard.setData(ClipboardData(text: md)));
                  Navigator.of(sheetCtx).pop();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Transcript copied as Markdown'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  }
                },
              ),
              const SizedBox(height: 8),
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-compact'),
                icon: Icons.compress_rounded,
                label: 'Compact context',
                color: c.textPrimary,
                enabled: true,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(onCompact());
                },
              ),
              if (advancedOptions.isNotEmpty &&
                  onApplyConfigOption != null) ...[
                const SizedBox(height: 8),
                _ActionRow(
                  tileKey: const ValueKey<String>(
                    'chat-action-advanced-options',
                  ),
                  icon: Icons.tune_rounded,
                  label: 'Advanced session options',
                  color: c.textSecondary,
                  enabled: true,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(
                      showAdvancedConfigOptionsSheet(
                        context,
                        options: advancedOptions,
                        onApply: onApplyConfigOption,
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(height: 8),
              _ActionRow(
                tileKey: const ValueKey<String>('chat-action-delete'),
                icon: Icons.delete_outline_rounded,
                label: 'Delete session',
                color: c.statusDanger,
                enabled: canManage,
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  final confirmed = await showDeleteSessionConfirmDialog(
                    context,
                    sessionTitle: title,
                  );
                  if (!confirmed || !context.mounted) return;
                  try {
                    await controller.deleteSession(
                      nodeId: nodeId,
                      sessionId: sessionId,
                    );
                    if (context.mounted) {
                      onDeleted();
                    }
                  } catch (err) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Delete failed: $err')),
                      );
                    }
                  }
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Secondary sheet shown only when a session exposes additional config options
/// beyond the inline composer pills.
Future<void> showAdvancedConfigOptionsSheet(
  BuildContext context, {
  required List<HubRemoteConfigOption> options,
  required Future<void> Function(HubRemoteConfigOption opt, String value)
  onApply,
}) {
  return showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: 0.85,
    builder: (sheetCtx) {
      final colors = sheetCtx.colors;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AerospaceSheetHandle(),
              Text(
                'Advanced Options',
                style: PolyglotTypography.displayTitle(colors.textPrimary),
              ),
              const SizedBox(height: 16),
              for (final opt in options) ...[
                Text(
                  opt.name,
                  style: PolyglotTypography.uiLabel(colors.textSecondary),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final choice in opt.options)
                      AerospacePillOption(
                        label: choice.name,
                        selected: choice.value == opt.currentValue,
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          unawaited(onApply(opt, choice.value));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
            ],
          ),
        ),
      );
    },
  );
}

final class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 76,
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.monoBadge(c.textSecondary, size: 11),
          ),
        ),
      ],
    );
  }
}

final class _ActionRow extends StatelessWidget {
  const _ActionRow({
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
