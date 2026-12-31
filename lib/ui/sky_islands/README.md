# `lib/ui/sky_islands` — Sky Islands Tokens & Spatial Primitives (`ADR 0014`)

Closed visual/motion token system and reusable gesture-driven spatial controls (surfaces, top crown arc dial, effort lever, crystal fission choice, 3D flip tile, hydraulic press, tear-off controls, and solo composer).

## Boundaries (Must NOT Enter)
- **No app-controller or transport coupling:** Keep primitives decoupled from `PdaController`, Relay Hub transport, and session persistence (only pure voice data models from `lib/state/pda_voice_models.dart` are imported by composer voice chrome).
- **Tear-off safety & structural decomposition:** `SkyIslandTearOffAction` is restricted to compact destructive controls (`height <= SkyIslandTokens.tearOffMaxControlHeight`). Split files by cohesive responsibilities and dependency direction rather than mechanical line count; org-wide `polyglot_guard` blocks new cross-file import cycles and new handwritten Dart `part`/`part of` directives (fan-out, mutable fields, and complexity are non-blocking PR advisories).

## File Responsibility Index
- `sky_islands.dart` — Library barrel exporting Sky Islands tokens and spatial primitives.
- `sky_island_tokens.dart`, `sky_island_surface.dart` — Altitude tiers, size classes, elevation specs, darkroom/frosted palettes, and unified glass surface with shadow/bevel painters.
- `sky_island_top_crown.dart`, `sky_island_arc_dial.dart`, `sky_island_arc_dial_overlay.dart`, `sky_island_arc_dial_solver.dart` — Shared top crown, 2-stage adaptive vector arc mode dial, drag rail overlay, and arc geometry solver.
- `sky_island_effort_lever.dart` (+ part `sky_island_effort_lever_overlay.dart`), `sky_island_effort_lever_solver.dart` — Ordered N-tier curved thumb-sweep lever, root-overlay bridge, and arc projection solver.
- `sky_island_fission_choice.dart`, `sky_island_fission_solver.dart`, `sky_island_fission_painters.dart` — Parametric N-shard crystal fission selector, lattice layout solver, and cleavage/glow painters.
- `sky_island_flip_tile.dart`, `sky_island_hydraulic_press.dart`, `sky_island_settings_constellation.dart` — 4-way 180-degree 3D boolean flip tile, 560ms inward hydraulic confirmation press, and open-sky settings constellation layout.
- `sky_island_tear_off_action.dart`, `sky_island_tear_off_chip.dart` (+ part `sky_island_tear_off_chip_parts.dart`) — Small-control outward tether tear-off action and directional tear-off chip with scroll-coexisting gesture recognizer.
- `sky_island_solo_composer.dart` (+ part `sky_island_solo_composer_gestures.dart`), `sky_island_solo_composer_chrome.dart`, `sky_island_solo_composer_solver.dart`, `sky_island_solo_composer_voice.dart`, `sky_island_composer_intake.dart` — Solo translucent composer, 120Hz gesture engine, attachment constellation and stop pebble chrome, mode/pose solver, acoustic voice halo/transcript/staged chip, and swallow rebound intake.

## Upstream / Downstream Map
- **Upstream callers:** `lib/ui/`, `lib/ui/home/`, `lib/ui/knowledge/`, `lib/ui/widgets/`, `lib/ui/workspace/`.
- **Downstream callees:** `lib/ui/widgets/` (`liquid_spring_physics.dart`, `polyglot_surface_theme.dart`, `room_style.dart`, `composer_attachments.dart`, `composer_intellisense.dart`), `lib/state/pda_voice_models.dart`, `package:polyglot_ui_kit`, `package:material_ui`.
