import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Saved origin coordinate pushed onto [KnowledgeJumpReturnStack] whenever the
/// user teleports via a `SourceAnchor` from Index Lens, Knowledge Card Sheet,
/// or a Floating Knowledge Island (`ADR 0016 Stage 2`).
@immutable
final class KnowledgeJumpOrigin {
  const KnowledgeJumpOrigin({
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
    this.scrollOffset = 0.0,
    this.entryId,
    this.jumpToken,
  });

  final String nodeId;
  final String sessionId;
  final String sessionTitle;
  final double scrollOffset;
  final String? entryId;
  final int? jumpToken;

  String get displayLabel {
    final cleanTitle = sessionTitle.trim();
    if (cleanTitle.isEmpty) return 'Origin';
    return cleanTitle;
  }
}

/// Bounded LIFO return stack powering the 1-tap `↩ Back` Jump Breadcrumb
/// across both same-session anchor jumps and cross-session portal hops.
final class KnowledgeJumpReturnStack extends ChangeNotifier {
  static const int maxDepth = 16;

  final List<KnowledgeJumpOrigin> _entries = <KnowledgeJumpOrigin>[];
  int _nextJumpToken = 0;
  bool _disposed = false;

  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;
  KnowledgeJumpOrigin? get peek => _entries.isEmpty ? null : _entries.last;

  /// Allocates a stack-scoped monotonic token for cross-session hops so
  /// multi-hop chains (`A -> B -> C`) never collide on token IDs.
  int allocateJumpToken() => ++_nextJumpToken;

  void push(KnowledgeJumpOrigin origin) {
    if (_disposed) return;
    if (_entries.length >= maxDepth) {
      _entries.removeAt(0);
    }
    _entries.add(origin);
    notifyListeners();
  }

  KnowledgeJumpOrigin? pop() {
    if (_disposed || _entries.isEmpty) return null;
    final popped = _entries.removeLast();
    notifyListeners();
    return popped;
  }

  /// Unwinds the return stack back through the entry identified by [token]
  /// (used when a cross-session route is popped via system/header Back so the
  /// breadcrumb stack stays strictly symmetrical with the navigator).
  bool unwindToToken(int token) {
    if (_disposed || _entries.isEmpty) return false;
    final idx = _entries.lastIndexWhere((e) => e.jumpToken == token);
    if (idx < 0) return false;
    _entries.removeRange(idx, _entries.length);
    notifyListeners();
    return true;
  }

  void clear() {
    if (_disposed || _entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Compact non-chat `↩ Back` return pill rendered when [returnStack] is
/// non-empty after a `SourceAnchor` jump (`ADR 0016 Stage 2`).
///
/// Strictly zero idle tickers and safe on `360x792dp` viewports.
final class KnowledgeJumpBreadcrumb extends StatelessWidget {
  const KnowledgeJumpBreadcrumb({
    super.key,
    required this.returnStack,
    required this.currentSessionId,
    required this.surface,
    required this.isRoomMode,
    required this.onReturnToOrigin,
  });

  final KnowledgeJumpReturnStack returnStack;
  final String currentSessionId;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final ValueChanged<KnowledgeJumpOrigin> onReturnToOrigin;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = isRoomMode ? palette.roomAccent : palette.studioAccent;

    return ListenableBuilder(
      listenable: returnStack,
      builder: (context, _) {
        final top = returnStack.peek;
        if (top == null) {
          return const SizedBox.shrink();
        }
        final depth = returnStack.length;
        final isSameSession = top.sessionId == currentSessionId;
        final backLabel = isSameSession
            ? 'Back to origin'
            : 'Back to ${top.displayLabel}';

        return Semantics(
          button: true,
          label: depth > 1 ? '$backLabel ($depth stops)' : backLabel,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 332, minHeight: 30),
            child: Material(
              key: const ValueKey<String>('knowledge-jump-breadcrumb'),
              color: surface.cardSurface.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(999),
              elevation: 3,
              shadowColor: palette.shadowColor.withValues(
                alpha: palette.isDark ? 0.36 : 0.12,
              ),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.55),
                    width: 0.85,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: InkWell(
                        key: const ValueKey<String>(
                          'knowledge-jump-breadcrumb-back',
                        ),
                        borderRadius: const BorderRadius.horizontal(
                          left: Radius.circular(999),
                        ),
                        onTap: () {
                          final popped = returnStack.pop();
                          if (popped != null) {
                            onReturnToOrigin(popped);
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 5.5, 8, 5.5),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.u_turn_left_rounded,
                                size: 13.5,
                                color: accent,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  backLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    surface.inkPrimary,
                                    size: 11.4,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (depth > 1) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '$depth',
                                    style: SkyIslandTokens.monoStyle(
                                      accent,
                                      size: 9.4,
                                      weight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      width: 0.75,
                      height: 16,
                      color: surface.hairlineBorder.withValues(alpha: 0.65),
                    ),
                    InkWell(
                      key: const ValueKey<String>(
                        'knowledge-jump-breadcrumb-clear',
                      ),
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(999),
                      ),
                      onTap: returnStack.clear,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(6, 5.5, 8, 5.5),
                        child: Icon(
                          Icons.close_rounded,
                          size: 13.5,
                          color: surface.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
