import 'package:flutter/widgets.dart';

import '../../state/pda_controller.dart';
import '../knowledge/knowledge_jump_breadcrumb.dart';

/// Return-stack and scroll-offset snapshot for cross-session jumps.
typedef ChatSessionJumpContext = ({
  KnowledgeJumpReturnStack returnStack,
  double scrollOffset,
});

/// Leaf host contract exposing active chat session metadata and navigation
/// hooks to descendant widgets without importing `chat_screen.dart`.
final class ChatSessionHostScope extends InheritedWidget {
  const ChatSessionHostScope({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
    required this.readJumpContext,
    required this.restoreJumpOrigin,
    required this.buildSessionRoute,
    this.jumpReturnStack,
    required super.child,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;
  final KnowledgeJumpReturnStack? jumpReturnStack;
  final ChatSessionJumpContext? Function() readJumpContext;
  final void Function({double? scrollOffset, String? entryId}) restoreJumpOrigin;
  final Route<void> Function({
    required PdaController controller,
    required String nodeId,
    required String sessionId,
    KnowledgeJumpReturnStack? jumpReturnStack,
  }) buildSessionRoute;

  static ChatSessionHostScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ChatSessionHostScope>();

  @override
  bool updateShouldNotify(covariant ChatSessionHostScope oldWidget) =>
      !identical(controller, oldWidget.controller) ||
      nodeId != oldWidget.nodeId ||
      sessionId != oldWidget.sessionId ||
      !identical(jumpReturnStack, oldWidget.jumpReturnStack);
}
