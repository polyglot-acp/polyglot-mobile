import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';
import '../state/pda_diagnostics_log.dart';

enum _LogFilter { all, errors, pu, sync, relay, local, updater }

/// Full-screen in-app diagnostics log viewer for ADB-free troubleshooting.
///
/// Displays newest entries first from [PdaDiagnosticsLog]'s bounded ring
/// buffer with category/severity filters, expandable stack traces, and
/// one-tap clipboard export.
final class DiagnosticsLogScreen extends StatefulWidget {
  const DiagnosticsLogScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<DiagnosticsLogScreen> createState() => _DiagnosticsLogScreenState();
}

final class _DiagnosticsLogScreenState extends State<DiagnosticsLogScreen> {
  _LogFilter _filter = _LogFilter.all;
  final Set<PdaLogEntry> _expandedEntries = Set<PdaLogEntry>.identity();

  PdaDiagnosticsLog get _log => widget.controller.diagnosticsLog;

  List<PdaLogEntry> _filteredEntries() {
    final list = switch (_filter) {
      _LogFilter.all => _log.filtered(),
      _LogFilter.errors => _log.filtered(minLevel: PdaLogLevel.warn),
      _LogFilter.pu => _log.filtered(category: 'pu'),
      _LogFilter.sync => _log.filtered(category: 'sync'),
      _LogFilter.relay => _log.filtered(category: 'relay'),
      _LogFilter.local => _log.filtered(category: 'local'),
      _LogFilter.updater => _log.filtered(category: 'updater'),
    };
    return list.reversed.toList();
  }

  Future<void> _copyLogs() async {
    final (minLevel, category) = switch (_filter) {
      _LogFilter.all => (null, null),
      _LogFilter.errors => (PdaLogLevel.warn, null),
      _LogFilter.pu => (null, 'pu'),
      _LogFilter.sync => (null, 'sync'),
      _LogFilter.relay => (null, 'relay'),
      _LogFilter.local => (null, 'local'),
      _LogFilter.updater => (null, 'updater'),
    };
    final connSummary = widget.controller.isPaired
        ? 'paired=${widget.controller.connectionState.name}, nodes=${widget.controller.nodes.length}'
        : 'local-only, ffi=${widget.controller.localDiagnostics.ffiLoaded}';
    final text = _log.formatPlainText(
      minLevel: minLevel,
      category: category,
      version: widget.controller.selfUpdater.localVersion,
      connectionSummary: connSummary,
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied diagnostics (${_filteredEntries().length} lines)'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _log,
      builder: (context, _) {
        final c = context.colors;
        final entries = _filteredEntries();
        final errWarnCount = _log.errorCount + _log.warnCount;

        return Scaffold(
          backgroundColor: c.bgCanvas,
          appBar: AppBar(
            backgroundColor: c.bgCanvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Diagnostics Log',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 15,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${_log.length}/${_log.maxEntries} buffered · ${_log.errorCount} err · ${_log.warnCount} warn',
                  style: PolyglotTypography.monoBadge(c.textMuted, size: 10.5),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Copy diagnostics',
                icon: Icon(
                  Icons.copy_rounded,
                  size: 19,
                  color: c.accentPrimary,
                ),
                onPressed: _copyLogs,
              ),
              IconButton(
                tooltip: 'Clear logs',
                icon: Icon(
                  Icons.delete_sweep_outlined,
                  size: 19,
                  color: c.textSecondary,
                ),
                onPressed: _log.isEmpty
                    ? null
                    : () {
                        _expandedEntries.clear();
                        _log.clear();
                      },
              ),
              const SizedBox(width: 2),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(height: 1, thickness: 1, color: c.borderSubtle),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Row(
                    children: [
                      _FilterChip(
                        label: 'All (${_log.length})',
                        selected: _filter == _LogFilter.all,
                        onTap: () => setState(() {
                          _filter = _LogFilter.all;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: errWarnCount > 0
                            ? 'Err/Warn ($errWarnCount)'
                            : 'Err/Warn',
                        selected: _filter == _LogFilter.errors,
                        accentDanger: _log.errorCount > 0,
                        onTap: () => setState(() {
                          _filter = _LogFilter.errors;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        key: const ValueKey<String>('diag-filter-pu'),
                        label: 'PU',
                        selected: _filter == _LogFilter.pu,
                        onTap: () => setState(() {
                          _filter = _LogFilter.pu;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'Sync',
                        selected: _filter == _LogFilter.sync,
                        onTap: () => setState(() {
                          _filter = _LogFilter.sync;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        key: const ValueKey<String>('diag-filter-relay'),
                        label: 'Relay',
                        selected: _filter == _LogFilter.relay,
                        onTap: () => setState(() {
                          _filter = _LogFilter.relay;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'Local',
                        selected: _filter == _LogFilter.local,
                        onTap: () => setState(() {
                          _filter = _LogFilter.local;
                          _expandedEntries.clear();
                        }),
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'Updater',
                        selected: _filter == _LogFilter.updater,
                        onTap: () => setState(() {
                          _filter = _LogFilter.updater;
                          _expandedEntries.clear();
                        }),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 1, color: c.borderSubtle),
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Text(
                            'No matching diagnostic entries yet.',
                            style: PolyglotTypography.monoBadge(
                              c.textMuted,
                              size: 11.5,
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                          itemCount: entries.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 12, color: c.borderSubtle),
                          itemBuilder: (context, index) {
                            final entry = entries[index];
                            final hasDetail =
                                entry.detail != null &&
                                entry.detail!.isNotEmpty;
                            final expanded = _expandedEntries.contains(entry);
                            final levelColor = switch (entry.level) {
                              PdaLogLevel.error => c.statusDanger,
                              PdaLogLevel.warn => c.accentSecondary,
                              PdaLogLevel.info => c.statusOk,
                              PdaLogLevel.debug => c.textMuted,
                            };

                            final toggleExpand = hasDetail
                                ? () {
                                    setState(() {
                                      if (expanded) {
                                        _expandedEntries.remove(entry);
                                      } else {
                                        _expandedEntries.add(entry);
                                      }
                                    });
                                  }
                                : null;

                            return InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: toggleExpand,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        StatusDot(color: levelColor, size: 5.5),
                                        const SizedBox(width: 6),
                                        Text(
                                          entry.formattedTime,
                                          style: PolyglotTypography.monoBadge(
                                            c.textMuted,
                                            size: 10,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: c.bgSubtle,
                                            borderRadius: BorderRadius.circular(
                                              4,
                                            ),
                                            border: Border.all(
                                              color: c.borderSubtle,
                                            ),
                                          ),
                                          child: Text(
                                            entry.category.toUpperCase(),
                                            style: PolyglotTypography.monoBadge(
                                              c.textSecondary,
                                              size: 9.5,
                                            ),
                                          ),
                                        ),
                                        if (hasDetail) ...[
                                          const Spacer(),
                                          Icon(
                                            expanded
                                                ? Icons.expand_less_rounded
                                                : Icons.expand_more_rounded,
                                            size: 16,
                                            color: c.textMuted,
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    SelectableText(
                                      entry.message,
                                      onTap: toggleExpand,
                                      style: PolyglotTypography.monoBadge(
                                        entry.level == PdaLogLevel.error
                                            ? c.statusDanger
                                            : c.textPrimary,
                                        size: 11.5,
                                      ),
                                    ),
                                    if (hasDetail && expanded) ...[
                                      const SizedBox(height: 6),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: c.bgSubtle,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          border: Border.all(
                                            color: c.borderSubtle,
                                          ),
                                        ),
                                        child: SelectableText(
                                          entry.detail!,
                                          style: PolyglotTypography.monoBadge(
                                            c.textSecondary,
                                            size: 10,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

final class _FilterChip extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.accentDanger = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool accentDanger;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final activeColor = accentDanger ? c.statusDanger : c.accentPrimary;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? activeColor.withValues(alpha: 0.14) : c.bgSubtle,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? activeColor : c.borderSubtle),
        ),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(
            selected
                ? activeColor
                : (accentDanger ? c.statusDanger : c.textSecondary),
            size: 10.5,
          ),
        ),
      ),
    );
  }
}
