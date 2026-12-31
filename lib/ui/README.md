# `lib/ui` — Root Flutter Screens & Presentation Layer

Top-level Flutter application shell (`PdaApp`), primary mobile screens, timeline stability helpers, and feature-scoped presentation subdirectories.

## Boundaries (Must NOT Enter)
- **Presentation layer only:** All Flutter widgets belong under `lib/ui/` (never in `lib/state/`), while durable state, Relay transport, local FFI, and disk persistence belong in `lib/state/` or `lib/knowledge/`.
- **Mobile-only & structural decomposition:** Never introduce desktop-only plugins (`AGENTS.md`). Split files by cohesive responsibilities and dependency direction rather than mechanical line count; org-wide `polyglot_guard` blocks new cross-file import cycles and new handwritten Dart `part`/`part of` directives (fan-out, mutable fields, and complexity are non-blocking PR advisories).

## File & Subdirectory Index
- `pda_app.dart` — Root `MaterialApp` wiring cached Aerospace Light/Dark themes, app lifecycle callbacks, and pairing vs. home routing.
- `pairing_screen.dart` — Onboarding, Relay Hub health check / pairing code redemption, and offline Local Mode entry.
- `nodes_sessions_screen.dart` (+ parts `nodes_sessions_screen_actions.dart`, `nodes_sessions_screen_feed.dart`, `nodes_sessions_screen_voice.dart`, `nodes_sessions_screen_workspace.dart`) — Home screen hosting node/session feeds, Omnibar dispatch and voice capture, search, and Singularity workspace wiring.
- `chat_screen.dart` — Thin 5-layer Aerospace streaming chat assembly shell coordinating standalone controllers and layer widgets under `lib/ui/chat/` (zero `part`/`part of` directives).
- `chat_timeline_stability.dart` — Per-session persistent thought/tool expansion controller and anchored reverse scroll controller.
- `terminal_screen.dart`, `diagnostics_log_screen.dart` — Embedded PRoot Ubuntu ARM64 Linux terminal and ADB-free in-app diagnostics log viewer.
- **Subdirectories:** `chat/` (Standalone chat screen controllers, timeline projection, composer dock, overlays, knowledge/workspace layers, and `ChatSessionHostScope` — see `chat/README.md`), `home/` (Home Omnibar, session/knowledge feeds, target/project/settings overlays), `knowledge/` (KB cards, folders, compaction, scrubber, jump breadcrumb), `settings/` (Settings and developer diagnostics screens), `sheets/` (Provider, branch fanout, and settings sheets), `sky_islands/` (ADR 0014 spatial primitives — see `sky_islands/README.md`), `widgets/` (Shared transcript/Markdown/overlay widgets — see `widgets/README.md`), `workspace/` (2D Sky Islands physics stage and Singularity deck — see `workspace/README.md`).

## Upstream / Downstream Map
- **Upstream callers:** `lib/main.dart`, plus `lib/ui/settings/` and `lib/ui/widgets/` referencing screens or timeline stability controllers.
- **Downstream callees:** `lib/state/`, `lib/knowledge/`, `lib/ui/*` subdirectories, `package:polyglot_core`, `package:polyglot_ui_kit`, `package:material_ui`.
