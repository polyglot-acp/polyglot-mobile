import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Trigger source for a cross-session or same-session return stack frame.
enum CrossSessionJumpKind {
  /// Jump triggered from a Knowledge Base `SourceAnchor` (`From · ... ↗`).
  knowledgeAnchor,

  /// Jump triggered from a Session MCP portal chip, Fleet Drawer, or child
  /// completion portal (`↗`).
  sessionPortal,

  /// Jump triggered from an inline `@session:<id>` reference.
  sessionReference,
}

/// Saved origin coordinate pushed onto [KnowledgeJumpReturnStack] whenever the
/// user teleports across sessions (or to an earlier anchor in the same
/// session) via a KB `SourceAnchor`, a Session MCP portal, or an `@session`
/// reference (`ADR 0016 Stage 2` + universal cross-session return stack).
@immutable
final class KnowledgeJumpOrigin {
  const KnowledgeJumpOrigin({
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
    this.scrollOffset = 0.0,
    this.entryId,
    this.jumpToken,
    this.sourceKind = CrossSessionJumpKind.knowledgeAnchor,
  });

  final String nodeId;
  final String sessionId;
  final String sessionTitle;
  final double scrollOffset;
  final String? entryId;
  final int? jumpToken;
  final CrossSessionJumpKind sourceKind;

  /// Canonical cross-session source node identifier.
  String get sourceNodeId => nodeId;

  /// Canonical cross-session source session identifier.
  String get sourceSessionId => sessionId;

  /// Canonical cross-session source session title.
  String get sourceTitle => sessionTitle;

  String get displayLabel {
    final cleanTitle = sessionTitle.trim();
    if (cleanTitle.isEmpty) return 'Origin';
    return cleanTitle;
  }
}

/// Universal cross-session return frame alias for [KnowledgeJumpOrigin].
typedef CrossSessionJumpFrame = KnowledgeJumpOrigin;

/// Universal cross-session LIFO return stack alias for
/// [KnowledgeJumpReturnStack].
typedef CrossSessionReturnStack = KnowledgeJumpReturnStack;

/// Bounded LIFO return stack powering the 1-tap return pill across KB
/// `SourceAnchor` jumps, Session MCP portals, and `@session` references.
final class KnowledgeJumpReturnStack extends ChangeNotifier {
  static const int maxDepth = 16;

  final List<KnowledgeJumpOrigin> _entries = <KnowledgeJumpOrigin>[];
  int _nextJumpToken = 0;
  bool _disposed = false;

  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;
  KnowledgeJumpOrigin? get peek => _entries.isEmpty ? null : _entries.last;
  List<KnowledgeJumpOrigin> get frames =>
      List<KnowledgeJumpOrigin>.unmodifiable(_entries);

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

/// Compact non-chat return pill rendered when [returnStack] is non-empty after
/// a KB `SourceAnchor` jump, Session MCP portal hop, or `@session` reference
/// jump (`ADR 0016 Stage 2` + universal cross-session return stack).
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
        final isDirectSessionReturn =
            !isSameSession &&
            top.sourceKind != CrossSessionJumpKind.knowledgeAnchor;
        final backLabel = isSameSession
            ? 'Back to origin'
            : (isDirectSessionReturn
                  ? top.displayLabel
                  : 'Back to ${top.displayLabel}');
        final semanticsBase = isDirectSessionReturn
            ? 'Return to ${top.displayLabel}'
            : backLabel;
        final leadingIcon = isDirectSessionReturn
            ? Icons.arrow_back_rounded
            : Icons.u_turn_left_rounded;

        return Semantics(
          button: true,
          label: depth > 1 ? '$semanticsBase ($depth stops)' : semanticsBase,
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
                                leadingIcon,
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
