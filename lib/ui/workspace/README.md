# `lib/ui/workspace` — 2D Sky Islands Spatial Workspace & Singularity Deck

Interactive 2D physics stage and isomorphic `Black Hole <-> KB` deck overlays layered over chat and home screens for peeling, floating, aligning, fusing, and recalling transcript/knowledge cards.

## Boundaries (Must NOT Enter)
- **No durable collection persistence here:** Stage-local physics and overlays live here; persisted Black Hole collections and KB cards live in `lib/state/singularity_workspace_controller.dart` and `lib/knowledge/`.
- **Zero idle backdrop sampling & structural decomposition:** `GravitationalLensBackdrop` unmounts its `BackdropFilter` when `fieldActivation <= 0.01`. Split files by cohesive responsibilities and dependency direction rather than mechanical line count; org-wide `polyglot_guard` blocks new cross-file import cycles and new handwritten Dart `part`/`part of` directives (fan-out, mutable fields, and complexity are non-blocking PR advisories).

## File Responsibility Index
- `sky_islands_stage_controller.dart` (+ part `sky_islands_stage_actions.dart`) — Demand-driven stage controller managing session-isolated viewport state and card float, promotion, recall, and group-fission actions.
- `sky_islands_engine.dart`, `sky_islands_models.dart`, `sky_islands_singularity_geometry.dart` — 2D damped-spring physics engine, physics tuning/body/overlay models, and responsive upper-half White-Hole Jet placement grid.
- `sky_islands_docking.dart`, `sky_islands_interactions.dart` — Magnetic column-alignment / zip-compress solver and slow-drag overlap fusion / Pauli-exclusion interaction solver.
- `sky_islands_overlay_layers.dart`, `sky_islands_painters.dart` — Stage and deck overlay layers, `KnowledgeCard` White-Hole launcher, gravitational field/affinity painters, and conditional lensing backdrop.
- `sky_islands_capsule_card.dart`, `peelable_message_wrapper.dart` — Floating/fused micro-capsule widget and orthogonal horizontal peel gesture wrapper for timeline cards.
- `singularity_deck_sheet.dart`, `singularity_deck_chrome.dart`, `singularity_deck_card.dart`, `singularity_mass_slot.dart` — Unified `Black Hole <-> KB` deck sheet, header/search/card body chrome, 4-way reorderable cards, and composer-embedded mass slot.

## Upstream / Downstream Map
- **Upstream callers:** `lib/ui/` (`chat_screen_workspace.dart`, `nodes_sessions_screen_workspace.dart`), `lib/ui/home/`.
- **Downstream callees:** `lib/state/` (`singularity_workspace_controller.dart`), `lib/knowledge/`, `lib/ui/sky_islands/`, `lib/ui/widgets/`, `lib/ui/knowledge/`, `package:polyglot_core`, `package:polyglot_ui_kit`.
