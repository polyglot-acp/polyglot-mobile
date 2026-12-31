# `lib/ui/chat` — Standalone Chat Screen Controllers, Models & Layer Widgets

Single-responsibility Dart libraries decomposed from `lib/ui/chat_screen.dart` with acyclic dependency flow, 120Hz zero-timeline-rebuild isolation, and symmetric session-switch / dispose lifecycles.

## Boundaries (Must NOT Enter)
- **Zero upward screen dependencies:** Files here MUST NOT import `lib/ui/chat_screen.dart` or `lib/ui/nodes_sessions_screen.dart`. Cross-session routing and test hooks are injected from `ChatScreen` via callbacks or `ChatSessionHostScope`.
- **Presentation layer only:** Durable session state, Relay transport, local FFI, and disk persistence remain in `lib/state/` or `lib/knowledge/`.
- **Zero `part`/`part of` or forwarding barrels:** Every file is an independent library imported directly by its consumers.

## File Index
- `chat_session_host_scope.dart` — Pure `InheritedWidget` (`ChatSessionHostScope`) exposing read-only host session coordinates (`controller`, `nodeId`, `sessionId`, `jumpReturnStack`), jump scroll/anchor callbacks, route builder, and `ChatSessionJumpContext`.
- `chat_timeline_models.dart` — Immutable transcript display rows, sealed `ChatTimelineItem` variants, `ChatTimelineSnapshotKey` memoization key, and `ChatSessionModeNotice` metadata.
- `chat_timeline_incremental_builder.dart` — Incremental O(tail) timeline projector (`IncrementalTimelineBuilder`) grouping streaming thought/tool/room-action runs, interleaving side-branch strips, and filtering unpersisted child-completion notices.
- `chat_session_config_controller.dart` — Optimistic session configuration controller (`ChatSessionConfigController`) tracking in-flight model/effort/mode switches, rollback timers, and top-arc preview summaries.
- `chat_status_banners.dart` — Shared chat status helpers (`chatStatusColor`, `chatCrownAlertBadgeText`, `openChatExternalUrl`), scroll-to-bottom orb, load-earlier history button, and Room/Studio empty-state views.
- `chat_room_whisper_peek.dart` — Room Mode overscroll whisper peek controller (`ChatRoomWhisperPeekController`) and self-contained `SingleTickerProviderStateMixin` host widget (`ChatRoomWhisperPeekHost`).
- `chat_voice_capture_controller.dart` — Press-and-hold voice capture state machine (`ChatVoiceCaptureController`) owning audio recorder lifecycle, 120Hz PCM level updates, cancel threshold, and upload/send dispatch.
- `chat_composer_intellisense_controller.dart` — Slash-command (`/`) and `@file` mention popup controller (`ChatComposerIntellisenseController`) with debounced remote search and token replacement.
- `chat_attachment_queue_controller.dart` — Pending attachment staging, camera/gallery/file picking, remote upload cancellation tokens, and atomic send-preparation (`ChatAttachmentQueueController`).
- `chat_composer_controller.dart` — Composite composer coordinator (`ChatComposerController`) owning text input, focus, prompt dispatch/queue/steer, branch reply/land/prune/cancel, provider switch, fanout arming, and dock height isolation.
- `chat_composer_dock.dart` — Layer 4 (Altitude 1) translucent Solo Sky Island composer dock (`ChatComposerDock`), approval sheet host, queue rail, and local voice/intellisense/attachment subscriptions.
- `chat_timeline_controller.dart` — Immutable per-build `ChatSessionFrame` resolver and `ChatTimelineController` owning anchored scrolling, expansion persistence, viewport memoization, and Room peek wiring.
- `chat_timeline_viewport.dart` — Layer 1 (Altitude 0) recede canvas host (`ChatTimelineCanvasLayer`) and memoized bottom-anchored reverse transcript `ListView` (`ChatTimelineViewport`).
- `chat_header_and_overlays.dart` — `ChatOverlayStateController`, `ChatSessionPopScope`, Layer 3 top-arc header (`ChatFloatingHeaderLayer`), and Layers 4.8 & 5 Fleet Drawer / SETTINGS constellation (`ChatAltitude2OverlaysLayer`).
- `chat_knowledge_layers.dart` — `ChatKnowledgeCoordinator` and Layer 2 spatial navigation widgets (`ChatKnowledgeScrubberLayer`, `ChatKnowledgeHeaderFeedbackStack`, `ChatKnowledgeAnchorWrapper`).
- `chat_workspace_layers.dart` — `ChatWorkspaceCoordinator`, `ChatWorkspaceStageHost`, Layer 4.2 physics overlay (`ChatWorkspacePhysicsLayer`), and Layer 4.5 Black Hole ⇄ KB deck (`ChatWorkspaceDeckLayer`).

## Upstream / Downstream Map
- **Upstream callers:** `lib/ui/chat_screen.dart`, `lib/ui/widgets/polyglot_session_portal.dart`, and unit/widget tests under `test/`.
- **Downstream callees:** `lib/state/`, `lib/knowledge/`, `lib/ui/chat_timeline_stability.dart`, `lib/ui/knowledge/`, `lib/ui/sheets/`, `lib/ui/sky_islands/`, `lib/ui/widgets/`, `lib/ui/workspace/`, `package:polyglot_core`, `package:polyglot_ui_kit`, `package:material_ui`.
