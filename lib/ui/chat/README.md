# `lib/ui/chat` — Chat Session Leaf Contracts

Leaf interfaces shared between `lib/ui/chat_screen.dart` and descendant UI widgets so portal/card components consume active chat host capabilities without importing `chat_screen.dart`.

## Boundaries (Must NOT Enter)
- **Zero upward screen/card dependencies:** Files here MUST NOT import `lib/ui/chat_screen.dart`, `lib/ui/nodes_sessions_screen.dart`, or widget/card libraries under `lib/ui/widgets/`.
- **Presentation contracts only:** Durable session state and transport logic remain in `lib/state/`.

## File Index
- `chat_session_host_scope.dart` — Pure `InheritedWidget` (`ChatSessionHostScope`) exposing read-only host session coordinates (`controller`, `nodeId`, `sessionId`, `jumpReturnStack`), jump scroll/anchor callbacks (`readJumpContext`, `restoreJumpOrigin`), route builder (`buildSessionRoute`), and `ChatSessionJumpContext`.

## Upstream / Downstream Map
- **Upstream callers:** `lib/ui/chat_screen.dart` (provider), `lib/ui/widgets/polyglot_session_portal.dart` (consumer).
- **Downstream callees:** `package:flutter/widgets.dart`, `lib/state/pda_controller.dart`, `lib/ui/knowledge/knowledge_jump_breadcrumb.dart`.
